export interface HostStatus {
  pid: number;
  exitCode: number;
}
export const startHost: (dataDirectory: string, runtimeDirectory: string) => number;
export const stopHost: () => void;
export const hostStatus: () => HostStatus;
