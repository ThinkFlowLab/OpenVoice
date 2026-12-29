import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LOG_DOMAIN, LOG_TAG } from './BuildInfo';
import { hostRuntime } from './HostRuntime';

@Component
export struct HostRuntimePanel {
  @StorageLink('hostState') hostState: string = 'stopped';
  @StorageLink('hostMessage') status: string = 'Local Host is stopped.';
  @State busy: boolean = false;
  @State details: string = '';

  private async start(): Promise<void> {
    this.busy = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await hostRuntime.start(context);
    } catch (error) {
      this.status = error instanceof Error ? error.message : JSON.stringify(error);
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Host startup preparation failed: %{public}s', this.status);
    } finally {
      this.busy = false;
    }
  }

  private stop(): void {
    hostRuntime.stop();
  }

  private readLogs(): void {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const parts: string[] = [];
      for (const name of ['host.log', 'workers.log']) {
        const path = context.filesDir + '/host/' + name;
        if (fileIo.accessSync(path)) {
          const length = fileIo.statSync(path).size;
          parts.push(name + '\n' + fileIo.readTextSync(path, { offset: Math.max(0, length - 4096), length: 4096 }));
        }
      }
      this.details = parts.join('\n\n');
    } catch (error) {
      this.details = error instanceof Error ? error.message : JSON.stringify(error);
    }
  }

  build() {
    Column({ space: 12 }) {
      Text('Local CPU Host').fontSize(17).fontWeight(FontWeight.Medium).fontColor('#182039')
      Text('Uses existing local GGUF files. Starts the local /v1/listen service.')
        .fontSize(13).fontColor('#667085')
      Row({ space: 12 }) {
        Button('Start / Retry Host').enabled(!this.busy && (this.hostState === 'stopped' || this.hostState === 'failed'))
          .onClick(() => { void this.start(); })
        Button('Stop Host').onClick(() => { this.stop(); })
        Button('Read runtime log tails').onClick(() => { this.readLogs(); })
      }
      Text(this.status).fontSize(12).fontColor('#667085').width('100%')
      if (this.details.length > 0) {
        Text(this.details).fontSize(11).fontColor('#344054').width('100%')
          .copyOption(CopyOptions.LocalDevice)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .padding(24)
    .width('100%')
    .backgroundColor('#FFFFFF')
    .borderRadius(18)
  }
}
