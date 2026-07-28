// Token 存储层（P1.2 / S3）：内存缓存 + AssetStoreKit 加密持久化。
// S3 安全修复：原实现把 JWT 明文存 preferences（不加密落盘），设备越狱/备份即可提取长期凭证。
// 现改用 @kit.AssetStoreKit，由系统密钥库加密存储，设备级安全，无需自建密钥管理。
// 独立成模块，解耦 http（读 token 注入 header）与 auth（登录写 token）的循环依赖。
import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'Starward';

// 资产别名：在系统密钥库中唯一标识本 app 的鉴权 token。
const TOKEN_ALIAS: Uint8Array = new util.TextEncoder().encodeInto('starward_auth_token');

// 内存缓存：同步可读，避免每次请求都走异步密钥库。
let memoryToken: string | undefined = undefined;

// 同步读取内存中的 token（供 http 注入 header）。未加载过则返回 undefined。
export function getToken(): string | undefined {
  return memoryToken;
}

// 从 AssetStoreKit 载入内存并返回；用于冷启动时恢复持久化 token。
export async function loadToken(): Promise<string | undefined> {
  const secret: Uint8Array | undefined = await querySecret();
  if (secret !== undefined && secret.length > 0) {
    memoryToken = new util.TextDecoder().decodeToString(secret);
    return memoryToken;
  }
  return undefined;
}

// 写入内存并加密持久化到系统密钥库。
export async function setToken(token: string): Promise<void> {
  memoryToken = token;
  const secret: Uint8Array = new util.TextEncoder().encodeInto(token);
  const attr: asset.AssetMap = new Map();
  attr.set(asset.Tag.ALIAS, TOKEN_ALIAS);
  attr.set(asset.Tag.SECRET, secret);
  attr.set(asset.Tag.SYNC_TYPE, asset.SyncType.NOT_NEED_CLOUD);
  try {
    await asset.add(attr);
  } catch (e) {
    // 已存在同名资产（重复登录 / token 刷新）→ 改为更新密钥值。
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, TOKEN_ALIAS);
    const update: asset.AssetMap = new Map();
    update.set(asset.Tag.SECRET, secret);
    await asset.update(query, update);
  }
}

// 清除内存与加密持久化 token（登出场景）。
export async function clearToken(): Promise<void> {
  memoryToken = undefined;
  const query: asset.AssetMap = new Map();
  query.set(asset.Tag.ALIAS, TOKEN_ALIAS);
  try {
    await asset.remove(query);
  } catch (e) {
    // 资产不存在（如首次未登录）时 remove 会抛错，忽略即可。
    hilog.info(DOMAIN, TAG, '%{public}s', 'token 资产不存在，无需清除');
  }
}

// 按别名查询已存 token 的密文；不存在或查询失败返回 undefined。
async function querySecret(): Promise<Uint8Array | undefined> {
  const query: asset.AssetMap = new Map();
  query.set(asset.Tag.ALIAS, TOKEN_ALIAS);
  query.set(asset.Tag.RETURN_TYPE, asset.Tag.SECRET);
  try {
    const res: Array<asset.AssetMap> = await asset.query(query);
    if (res.length === 0) {
      return undefined;
    }
    return res[0].get(asset.Tag.SECRET) as Uint8Array;
  } catch (e) {
    const msg: string = (e instanceof Error) ? e.message : String(e);
    hilog.error(DOMAIN, TAG, '查询 token 资产失败: %{public}s', msg);
    return undefined;
  }
}
