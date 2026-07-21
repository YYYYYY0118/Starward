// 鉴权层（P1.2）：设备号登录换 JWT，并写入 tokenStore。
// 对齐后端 POST /api/auth/device-login 契约（camelCase 请求/响应）。
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { post, setUnauthorizedHandler } from './http';
import { authentication } from '@kit.AccountKit';
import { getToken, loadToken, setToken, clearToken } from './tokenStore';

const PREF_NAME: string = 'starward';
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

// 会话过期（401）：清掉失效 token 并回到入口/登录页，由用户重新登录。
// 不再静默游客重登——否则华为/手机号用户会被顶替成游客账号，原数据失联（身份错乱）。
// 经 AppStorage 'needOnboarding' 触发 Index 的 @Watch 重弹入口页。
export async function onSessionExpired(): Promise<void> {
  await clearToken();
  AppStorage.setOrCreate('needOnboarding', true);
}

// 登出（方案 B：退出即取消华为授权）：
// 1) 取消华为授权（账号级，存于华为系统，使下次登录重新弹授权面板、可换号）；
//    失败/已取消/未授权均可忽略——目标是达成"未授权"态。
// 2) 清本地 token（设备号保留，下次登录复用同一 user）。
// 3) 重置引导态 onboarding_seen='0'，并通过 AppStorage 全局标志触发引导页重弹（Index 监听）。
export async function logout(): Promise<void> {
  // 后端主动吊销当前 token（jti 写入 RevokedToken），使旧 JWT 立即失效。
  const token: string | undefined = getToken();
  if (token !== undefined && token.length > 0) {
    try {
      await post<object>('/api/auth/logout', {});
    } catch (e) {
      console.error('[Starward] logout backend revoke failed (ignored):', e);
    }
  }
  try {
    const provider = new authentication.HuaweiIDProvider();
    const cancelReq = provider.createCancelAuthorizationRequest();
    const controller = new authentication.AuthenticationController(getContext());
    await controller.executeRequest(cancelReq);
  } catch (e) {
    // 取消授权失败/已取消/未授权都视为达成"未授权"态，忽略
    console.error('[Starward] Cancel Huawei authorization failed (ignored):', e);
  }
  await clearToken();
  const pref: preferences.Preferences = await getPref();
  await pref.put('onboarding_seen', '0');
  // 清除华为账号昵称/头像，退出后「我的」页回退到默认「摘星人」展示
  await pref.put('hw_nickname', '');
  await pref.put('hw_avatar', '');
  await pref.flush();
  AppStorage.setOrCreate('needOnboarding', true);
}

// ——— 账号体系（F11）：华为一键登录 + 手机号验证码登录 ———

export interface HuaweiLoginRequest {
  authorizationCode: string;
  unionId: string;
}

export interface HuaweiLoginResponse {
  accessToken: string;
  tokenType: string;
}

// 华为登录：前端用 Account Kit 拿 authorizationCode + unionId（unionId 由授权响应
// AuthorizationWithHuaweiIDCredential 直接提供），后端验证授权码真实性后建/绑账号并返回 JWT。
export async function huaweiLogin(authorizationCode: string, unionId: string): Promise<string> {
  const body: HuaweiLoginRequest = { authorizationCode: authorizationCode, unionId: unionId };
  const resp: HuaweiLoginResponse = await post<HuaweiLoginResponse>('/api/auth/huawei-login', body);
  await setToken(resp.accessToken);
  return resp.accessToken;
}

export interface PhoneSendCodeRequest {
  phone: string;
}

export interface PhoneSendCodeResponse {
  sent: boolean;
}

// 发送短信验证码（后端未配置短信商时走 dev mock）。
export async function phoneSendCode(phone: string): Promise<void> {
  const body: PhoneSendCodeRequest = { phone: phone };
  await post<PhoneSendCodeResponse>('/api/auth/phone-send-code', body);
}

export interface PhoneLoginRequest {
  phone: string;
  code: string;
}

export interface PhoneLoginResponse {
  accessToken: string;
  tokenType: string;
}

// 手机号验证码登录：校验通过后返回 JWT 并写入 tokenStore。
export async function phoneLogin(phone: string, code: string): Promise<string> {
  const body: PhoneLoginRequest = { phone: phone, code: code };
  const resp: PhoneLoginResponse = await post<PhoneLoginResponse>('/api/auth/phone-login', body);
  await setToken(resp.accessToken);
  return resp.accessToken;
}

// 注册 401 处理器：HTTP 层收到 401 时清掉失效 token 并设备号重登录，自动重试一次。
// 模块级注册（auth.ts 被导入即生效），解耦 http.ts 对 auth.ts 的反向依赖。
setUnauthorizedHandler(onSessionExpired);
