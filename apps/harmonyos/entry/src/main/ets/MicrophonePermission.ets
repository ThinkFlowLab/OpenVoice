import { abilityAccessCtrl, common, PermissionRequestResult, Permissions } from '@kit.AbilityKit';

const MICROPHONE_PERMISSION: Permissions = 'ohos.permission.MICROPHONE';

export async function hasMicrophonePermission(context: common.UIAbilityContext): Promise<boolean> {
  const result = await abilityAccessCtrl.createAtManager().checkAccessToken(
    context.applicationInfo.accessTokenId, MICROPHONE_PERMISSION);
  return result === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
}

export async function refreshMicrophonePermission(context: common.UIAbilityContext): Promise<boolean> {
  try {
    const granted = await hasMicrophonePermission(context);
    AppStorage.setOrCreate('microphonePermissionStatus', granted ? 'granted' : 'not-granted');
    AppStorage.setOrCreate('microphonePermissionError', '');
    return granted;
  } catch (error) {
    AppStorage.setOrCreate('microphonePermissionStatus', 'query-failed');
    AppStorage.setOrCreate('microphonePermissionError', 'Unable to check microphone access: ' + String(error));
    throw error as Error;
  }
}

export async function requestMicrophonePermission(context: common.UIAbilityContext): Promise<boolean> {
  AppStorage.setOrCreate('microphonePermissionStatus', 'requesting');
  AppStorage.setOrCreate('microphonePermissionError', '');
  try {
    if (await hasMicrophonePermission(context)) {
      AppStorage.setOrCreate('microphonePermissionStatus', 'granted');
      return true;
    }
  } catch (error) {
    AppStorage.setOrCreate('microphonePermissionStatus', 'query-failed');
    AppStorage.setOrCreate('microphonePermissionError', 'Unable to check microphone access: ' + String(error));
    return false;
  }

  try {
    const result = await (abilityAccessCtrl.createAtManager().requestPermissionsFromUser(
      context, [MICROPHONE_PERMISSION]) as Promise<PermissionRequestResult>);
    const granted = result.authResults[0] === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    AppStorage.setOrCreate('microphonePermissionStatus', granted ? 'granted' : 'denied');
    if (!granted) {
      AppStorage.setOrCreate('microphonePermissionError',
        'Microphone permission was not granted. Enable it in system Settings.');
    }
    return granted;
  } catch (error) {
    AppStorage.setOrCreate('microphonePermissionStatus', 'request-failed');
    AppStorage.setOrCreate('microphonePermissionError', 'Unable to request microphone access: ' + String(error));
    return false;
  }
}
