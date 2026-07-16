// 鉴权层（P1.2）：设备号登录换 JWT，并写入 tokenStore。
// 对齐后端 POST /api/auth/device-login 契约（camelCase 请求/响应）。
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { post } from './http';
import { getToken, loadToken, setToken, clearToken } from './tokenStore';

const PREF_NAME: string = 'goalkeeper';
const KEY_DEVICE_ID: string = 'device_id';

// 后端契约（camelCase）。
interface DeviceLoginRequest {
  deviceId: string;
  reminderOptions?: string[];
}

interface DeviceLoginResponse {
  accessToken: string;
  tokenType: string;
}

function getPref(): Promise<preferences.Preferences> {
  return preferences.getPreferences(getContext(), PREF_NAME);
}

// 生成或读取本机设备号：首次生成随机 UUID 并持久化，之后复用。
// 用本地 UUID 而非 ODID，规避隐私权限依赖（最小 user 设计）。
export async function getDeviceId(): Promise<string> {
  const pref: preferences.Preferences = await getPref();
  const existing: string = pref.getSync(KEY_DEVICE_ID, '') as string;
  if (existing.length > 0) {
    return existing;
  }
  const newId: string = util.generateRandomUUID();
  await pref.put(KEY_DEVICE_ID, newId);
  await pref.flush();
  return newId;
}

// 确保持有有效 token：内存 -> 持久化 -> 设备号登录。返回可用于后续请求的 token。
// 调用方（页面/Ability 生命周期）需保证处于 UI 上下文，以便 getContext() 生效。
export async function ensureAuthToken(reminderOptions?: string[]): Promise<string> {
  const mem: string | undefined = getToken();
  if (mem !== undefined && mem.length > 0) {
    return mem;
  }
  const stored: string | undefined = await loadToken();
  if (stored !== undefined && stored.length > 0) {
    return stored;
  }
  const deviceId: string = await getDeviceId();
  const body: DeviceLoginRequest = { deviceId: deviceId, reminderOptions: reminderOptions };
  const resp: DeviceLoginResponse = await post<DeviceLoginResponse>('/api/auth/device-login', body);
  await setToken(resp.accessToken);
  return resp.accessToken;
}

// 强制刷新 token：清除旧 token，重新设备号登录。
// 用于 401 场景（token 过期/无效），无需用户交互——设备号登录零用户成本。
export async function refreshAuthToken(): Promise<string> {
  await clearToken();
  const deviceId: string = await getDeviceId();
  const body: DeviceLoginRequest = { deviceId: deviceId };
  const resp: DeviceLoginResponse = await post<DeviceLoginResponse>('/api/auth/device-login', body);
  await setToken(resp.accessToken);
  return resp.accessToken;
}

// 登出：清除 token（设备号保留，下次登录复用同一 user）。
export async function logout(): Promise<void> {
  await clearToken();
}
