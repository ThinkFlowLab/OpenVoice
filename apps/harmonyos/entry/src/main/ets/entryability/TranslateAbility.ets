import { common, contextConstant, UIAbility } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';

let activeContext: common.UIAbilityContext | undefined;
let openingOperation: Promise<void> | undefined;

export async function openTranslate(context: common.UIAbilityContext): Promise<void> {
  if (activeContext) {
    await activeContext.showAbility();
    return;
  }
  if (openingOperation) {
    await openingOperation;
    return;
  }

  const operation = context.startAbility({ bundleName: 'dev.openvoice.pc', moduleName: 'entry',
    abilityName: 'TranslateAbility' }, {
    processMode: contextConstant.ProcessMode.ATTACH_TO_STATUS_BAR_ITEM,
    startupVisibility: contextConstant.StartupVisibility.STARTUP_SHOW
  });
  openingOperation = operation;
  try {
    await operation;
  } finally {
    if (openingOperation === operation) {
      openingOperation = undefined;
    }
  }
}

export default class TranslateAbility extends UIAbility {
  onWindowStageCreate(stage: window.WindowStage): void {
    activeContext = this.context;
    stage.on('windowStageEvent', (event) => {
      if (activeContext !== this.context) return;
      if (event === window.WindowStageEventType.ACTIVE || event === window.WindowStageEventType.INACTIVE) {
        AppStorage.setOrCreate('TranslateFocused', event === window.WindowStageEventType.ACTIVE);
      }
    });
    stage.loadContent('pages/Translate', (error) => {
      if (error.code && activeContext === this.context) {
        activeContext = undefined;
      }
    });
  }

  onWindowStageDestroy(): void {
    if (activeContext === this.context) {
      activeContext = undefined;
      AppStorage.setOrCreate('TranslateFocused', false);
    }
  }
}
