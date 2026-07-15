// Token 存储层（P1.2）：只负责鉴权 token 的内存缓存 + preferences 持久化。
// 独立成模块，解耦 http（读 token 注入 header）与 auth（登录写 token）的循环依赖。
import { preferences } from '@kit.ArkData';

const PREF_NAME: string = 'goalkeeper';
const KEY_TOKEN: string = 'auth_token';

// 内存缓存：同步可读，避免每次请求都走异步 preferences。
let memoryToken: string | undefined = undefined;

function getPref(): Promise<preferences.Preferences> {
  // 需在 UI 页面或 Ability 生命周期内首次调用（此时 getContext() 返回有效 UIAbilityContext）。
  return preferences.getPreferences(getContext(), PREF_NAME);
}

// 同步读取内存中的 token（供 http 注入 header）。未加载过则返回 undefined。
export function getToken(): string | undefined {
  return memoryToken;
}

// 从 preferences 载入内存并返回；用于冷启动时恢复持久化 token。
export async function loadToken(): Promise<string | undefined> {
  const pref: preferences.Preferences = await getPref();
  const stored: string = pref.getSync(KEY_TOKEN, '') as string;
  if (stored.length > 0) {
    memoryToken = stored;
    return memoryToken;
  }
  return undefined;
}

// 写入内存并持久化。
export async function setToken(token: string): Promise<void> {
  memoryToken = token;
  const pref: preferences.Preferences = await getPref();
  await pref.put(KEY_TOKEN, token);
  await pref.flush();
}

// 清除内存与持久化 token（登出场景）。
export async function clearToken(): Promise<void> {
  memoryToken = undefined;
  const pref: preferences.Preferences = await getPref();
  await pref.delete(KEY_TOKEN);
  await pref.flush();
}
