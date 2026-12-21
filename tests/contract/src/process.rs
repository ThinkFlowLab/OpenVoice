//! Keep the process-group leader waitable until the last group signal.
//! Only this module may wait on the child. No signalling after reaping.
use std::io;
use std::os::unix::process::CommandExt;
use std::process::{Child, Command, ExitStatus};
use std::thread;
use std::time::{Duration, Instant};

pub struct Group {
    child: Child,
    reaped: bool,
}

impl Group {
    pub fn spawn(cmd: &mut Command) -> io::Result<Self> {
        // Automatic reaping would invalidate the PID reservation. Inspect the
        // runner's disposition without changing it.
        // SAFETY: null act requests a query only, oldact points to valid storage.
        let mut action: libc::sigaction = unsafe { std::mem::zeroed() };
        if unsafe { libc::sigaction(libc::SIGCHLD, std::ptr::null(), &mut action) } != 0 {
            return Err(io::Error::last_os_error());
        }
        if action.sa_sigaction != libc::SIG_DFL || action.sa_flags & libc::SA_NOCLDWAIT != 0 {
            return Err(io::Error::other(
                "host cleanup requires normal SIGCHLD handling",
            ));
        }

        // A private session also prevents unrelated processes joining the group.
        // SAFETY: setsid is async-signal-safe. No allocation or locks in the child.
        unsafe {
            cmd.pre_exec(|| {
                if libc::setsid() == -1 {
                    return Err(io::Error::last_os_error());
                }
                Ok(())
            });
        }
        Ok(Self {
            child: cmd.spawn()?,
            reaped: false,
        })
    }

    #[cfg(test)]
    pub fn close_stdin(&mut self) {
        drop(self.child.stdin.take());
    }

    pub fn exited(&self) -> io::Result<bool> {
        if self.reaped {
            return Err(io::Error::other("host already reaped"));
        }
        loop {
            // SAFETY: zero-initialized output permits detecting no event even
            // on systems that leave siginfo unchanged for WNOHANG.
            let mut info: libc::siginfo_t = unsafe { std::mem::zeroed() };
            let rc = unsafe {
                libc::waitid(
                    libc::P_PID,
                    self.child.id() as libc::id_t,
                    &mut info,
                    libc::WEXITED | libc::WNOHANG | libc::WNOWAIT,
                )
            };
            if rc == 0 {
                // SAFETY: the only events requested are child exit events.
                return Ok(unsafe { info.si_pid() } != 0);
            }
            let err = io::Error::last_os_error();
            if err.kind() != io::ErrorKind::Interrupted {
                return Err(err);
            }
        }
    }

    fn signal(&self, signal: libc::c_int) -> io::Result<()> {
        // Fail closed on lost ownership (e.g. ECHILD). WNOWAIT leaves even
        // an exited leader unreaped so its numeric PGID cannot be recycled.
        let exited = self.exited()?;
        let pgid = self.child.id() as libc::pid_t;
        if pgid <= 1 {
            return Err(io::Error::other("invalid host group"));
        }
        // SAFETY: positive process group ID owned by this runner, as above.
        if unsafe { libc::killpg(pgid, signal) } == 0 {
            return Ok(());
        }
        let err = io::Error::last_os_error();
        if err.raw_os_error() == Some(libc::ESRCH) && (exited || self.exited()?) {
            return Ok(());
        }
        // On macOS killpg can return EPERM when only the waitable zombie
        // remains. Verify membership before treating that as an empty group.
        #[cfg(target_os = "macos")]
        if err.raw_os_error() == Some(libc::EPERM) && (exited || self.exited()?) {
            let mut members = [0 as libc::pid_t; 2];
            // SAFETY: writable PID array, buffer size in bytes. Two slots
            // distinguish a lone leader from any group with a second member.
            let count = unsafe {
                libc::proc_listpgrppids(
                    pgid,
                    members.as_mut_ptr().cast(),
                    std::mem::size_of_val(&members) as i32,
                )
            };
            if count == 1 && members[0] == pgid {
                return Ok(());
            }
        }
        Err(err)
    }

    pub fn terminate(&self) -> io::Result<()> {
        self.signal(libc::SIGTERM)
    }

    pub fn kill_and_reap(&mut self) -> io::Result<ExitStatus> {
        let delivery = self.signal(libc::SIGKILL);
        self.reap_after_kill(delivery)
    }

    fn reap_after_kill(&mut self, delivery: io::Result<()>) -> io::Result<ExitStatus> {
        // A group signal error is still a failure, even if the leader has
        // already exited. Reap a waitable leader before returning that error.
        // If it is still running, leave ownership with Drop for a final attempt.
        if let Err(error) = delivery {
            if self.exited()? {
                self.reaped = self.child.try_wait()?.is_some();
            }
            return Err(error);
        }
        let deadline = Instant::now() + Duration::from_secs(2);
        loop {
            if let Some(status) = self.child.try_wait()? {
                self.reaped = true;
                return Ok(status);
            }
            if Instant::now() >= deadline {
                return Err(io::Error::new(
                    io::ErrorKind::TimedOut,
                    "host did not exit after SIGKILL",
                ));
            }
            thread::sleep(Duration::from_millis(10));
        }
    }
}

impl Drop for Group {
    fn drop(&mut self) {
        if !self.reaped {
            if let Err(err) = self.kill_and_reap() {
                eprintln!("host cleanup: {err}")
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn signal_failure_is_reported_and_exited_leader_is_reaped() {
        let mut group = Group::spawn(Command::new("sh").args(["-c", "exit 23"])).unwrap();
        let deadline = Instant::now() + Duration::from_secs(2);
        while !group.exited().unwrap() {
            assert!(Instant::now() < deadline);
            thread::sleep(Duration::from_millis(10));
        }
        // Inject the syscall result without changing permissions or signalling
        // any other group. WNOWAIT must not have consumed the exit status.
        let denied = io::Error::from_raw_os_error(libc::EPERM);
        let error = group.reap_after_kill(Err(denied)).unwrap_err();
        assert_eq!(error.raw_os_error(), Some(libc::EPERM));
        assert!(group.reaped);
        assert_eq!(group.child.try_wait().unwrap().unwrap().code(), Some(23));
        assert!(group.exited().is_err());
    }
    #[test]
    fn failed_signal_preserves_ownership_of_a_live_group() {
        use std::os::unix::process::ExitStatusExt;
        let mut group = Group::spawn(Command::new("sleep").arg("4")).unwrap();
        let denied = io::Error::from_raw_os_error(libc::EPERM);
        let error = group.reap_after_kill(Err(denied)).unwrap_err();
        assert_eq!(error.raw_os_error(), Some(libc::EPERM));
        assert!(!group.exited().unwrap());
        assert_eq!(group.kill_and_reap().unwrap().signal(), Some(libc::SIGKILL));
        assert!(group.exited().is_err());
    }
}
