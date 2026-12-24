import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { BUILD_LABEL, LOG_DOMAIN, LOG_TAG } from '../BuildInfo';
import { clearOverlayWindow, failOverlaySetup, layoutOverlay, setOverlayAbility } from '../OverlayState';

export default class OverlayAbility extends UIAbility {
  private overlayWindow: window.Window | undefined;
  private stageDestroyed: boolean = false;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s OverlayAbility onCreate (hidden startup)', BUILD_LABEL);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.stageDestroyed = false;
    hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s OverlayAbility onWindowStageCreate', BUILD_LABEL);
    windowStage.loadContent('pages/OverlayPreview', (loadError) => {
      if (loadError.code) {
        const error = new Error(`Overlay content load failed: ${JSON.stringify(loadError)}`);
        hilog.error(LOG_DOMAIN, LOG_TAG, '%{public}s %{public}s', BUILD_LABEL, error.message);
        failOverlaySetup(error);
        return;
      }

      windowStage.getMainWindow().then(async (mainWindow) => {
        try {
          mainWindow.setWindowDecorVisible(false);
          mainWindow.setWindowTitleButtonVisible(false, false, false);
          mainWindow.setWindowBackgroundColor('#00000000');
          await mainWindow.setWindowTopmost(true);
          await mainWindow.setWindowFocusable(false);
          await mainWindow.setWindowTouchable(false);
          if (this.stageDestroyed) {
            return;
          }
          await layoutOverlay(mainWindow);
          if (this.stageDestroyed) { return; }
          this.overlayWindow = mainWindow;
          setOverlayAbility(this.context, mainWindow);
          hilog.info(LOG_DOMAIN, LOG_TAG,
            '%{public}s overlay ready (bottom-centered, topmost, non-focusable, non-touchable)', BUILD_LABEL);
        } catch (error) {
          const setupError = new Error(`Overlay window setup failed: ${JSON.stringify(error)}`);
          hilog.error(LOG_DOMAIN, LOG_TAG, '%{public}s %{public}s', BUILD_LABEL, setupError.message);
          failOverlaySetup(setupError);
        }
      }).catch((error: Error) => {
        const setupError = new Error(`Overlay main window lookup failed: ${JSON.stringify(error)}`);
        hilog.error(LOG_DOMAIN, LOG_TAG, '%{public}s %{public}s', BUILD_LABEL, setupError.message);
        failOverlaySetup(setupError);
      });
    });
  }

  onWindowStageDestroy(): void {
    this.stageDestroyed = true;
    hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s OverlayAbility onWindowStageDestroy', BUILD_LABEL);
    if (this.overlayWindow) {
      clearOverlayWindow(this.overlayWindow);
      this.overlayWindow = undefined;
    }
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s OverlayAbility onNewWant', BUILD_LABEL);
  }

  onForeground(): void {
    hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s OverlayAbility onForeground', BUILD_LABEL);
  }

  onBackground(): void {
    hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s OverlayAbility onBackground', BUILD_LABEL);
  }

  onDestroy(): void {
    hilog.info(LOG_DOMAIN, LOG_TAG, '%{public}s OverlayAbility onDestroy', BUILD_LABEL);
  }
}
