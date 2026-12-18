import { abilityAccessCtrl, common, PermissionRequestResult, Permissions } from '@kit.AbilityKit';

const MICROPHONE_PERMISSION: Permissions = 'ohos.permission.MICROPHONE';
let permissionRequestPending: boolean = false;
let permissionRequestVersion: number = 0;

export async function hasMicrophonePermission(context: common.UIAbilityContext): Promise<boolean> {
  const result = await abilityAccessCtrl.createAtManager().checkAccessToken(
    context.applicationInfo.accessTokenId, MICROPHONE_PERMISSION);
  return result === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
}

export async function refreshMicrophonePermission(context: common.UIAbilityContext): Promise<boolean> {
  const requestVersion = permissionRequestVersion;
  if (permissionRequestPending) {
    return false;
  }
  try {
    const granted = await hasMicrophonePermission(context);
    if (permissionRequestPending || permissionRequestVersion !== requestVersion) {
      return false;
    }
    AppStorage.setOrCreate('microphonePermissionStatus', granted ? 'granted' : 'not-granted');
    AppStorage.setOrCreate('microphonePermissionError', '');
    return granted;
  } catch (error) {
    if (permissionRequestPending || permissionRequestVersion !== requestVersion) {
      return false;
    }
    AppStorage.setOrCreate('microphonePermissionStatus', 'query-failed');
    AppStorage.setOrCreate('microphonePermissionError', 'Unable to check microphone access: ' + String(error));
    throw error as Error;
  }
}

export async function requestMicrophonePermission(context: common.UIAbilityContext): Promise<boolean> {
  if (permissionRequestPending) {
    return false;
  }
  permissionRequestPending = true;
  permissionRequestVersion += 1;
  try {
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
  } finally {
    permissionRequestPending = false;
    permissionRequestVersion += 1;
  }
}
