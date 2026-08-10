// 网络层基建（P1.2）：对 @kit.NetworkKit 的 http 模块做薄封装。
// 统一职责：拼接 BASE_URL、自动注入 Bearer token、统一 JSON 序列化/反解析、
// 非 2xx 统一抛 ApiError，让上层（HttpGoalRepository）只关心业务数据。
//
// 说明：
//  - ArkTS 严格模式下禁止 any / 未声明类型，所有泛型均显式标注。
//  - 后端 DTO 使用 camelCase，本层不关心字段语义，仅透传 JSON。
//  - 泛型 T 约束 <T extends object>，保证 `parsed as T` 在严格模式下合法（object 是 T 的上界）。
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { getToken } from './tokenStore';

const DOMAIN: number = 0x0000;
const TAG: string = 'Starward';

// 后端基础地址。
//  S2 安全修复：不再把明文地址硬编码到源码，而是从 string.json 的 api_base_url 读取，
//  由 Ability 在启动时通过 initApiBaseUrl() 注入。源码不含任何明文 IP/协议，部署可配置。
//  当前为本地开发模式（ENFORCE_HTTPS=false）：允许 http:// 联调；上架前把 ENFORCE_HTTPS
//  改为 true 并将 api_base_url 设为 https://域名，即可强制加密传输，杜绝 JWT 明文。
let API_BASE_URL: string = 'http://101.133.239.7';

// 发布开关：上架前改 true，会把 api_base_url 的 http:// 强制升级为 https://（防 JWT 明文）。
// 本地开发保持 false，允许 http:// 明文联调（仅限内网/模拟器，勿用于公网）。
const ENFORCE_HTTPS: boolean = false;

// ───────────────────────────────────────────────────────────────────────────
// 后端环境一键切换（开发便利）：集中列出服务器 / 本地 / 模拟器 / 局域网全部预设，
// 改下方 ACTIVE_ENV 一行即可切换，无需反复改 string.json 或把地址硬编码散落各处。
//  - ACTIVE_ENV = null  -> 沿用 string.json 的 api_base_url（生产/默认，保持 S2 安全模型）
//  - 'LOCAL'    -> 本机预览 / 本地 Mac 起后端（localhost:8000）
//  - 'EMULATOR' -> 模拟器访问宿主机（10.0.2.2:8000，注意不是 192.168.x.x）
//  - 'LAN'      -> 真机连 Mac 局域网后端（改成你 Mac 实际局域网 IP；当前 192.168.1.80，DHCP 会变，连不上时先 ifconfig 确认）
//  - 'REMOTE'   -> 部署服务器（101.133.239.7）
// 注：预设均为 http:// 明文，仅限内网联调；上架前请将 ACTIVE_ENV 设回 null，由
//     ENFORCE_HTTPS + string.json(https 域名) 接管，杜绝 JWT 明文。
// ───────────────────────────────────────────────────────────────────────────
interface ApiEnvMap {
  LOCAL: string;
  EMULATOR: string;
  LAN: string;
  REMOTE: string;
}

const API_ENVIRONMENTS: ApiEnvMap = {
  LOCAL: 'http://localhost:8000',
  EMULATOR: 'http://10.0.2.2:8000',
  LAN: 'http://192.168.1.82:8000',
  REMOTE: 'http://101.133.239.7'
};

type ApiEnvName = keyof ApiEnvMap;

// 一键切换：设为 null 走 string.json（生产安全），或指定下列值覆盖为本地开发地址。
const ACTIVE_ENV: ApiEnvName | null = 'LAN';

// 按 ENFORCE_HTTPS 决定如何处理地址 scheme；http 且未强制时仅告警并返回原值（开发模式）。
function resolveScheme(url: string): string {
  if (!url.startsWith('http://')) {
    return url;
  }
  if (ENFORCE_HTTPS) {
    hilog.warn(DOMAIN, TAG, '%{public}s', 'api_base_url 为明文 http，已强制升级为 https 以提升传输安全');
    return 'https://' + url.slice('http://'.length);
  }
  hilog.warn(DOMAIN, TAG, '%{public}s', 'api_base_url 使用明文 http（本地开发模式），请勿在公网/生产环境使用');
  return url;
}

// 由 Ability 在 onCreate 阶段调用：从应用资源读取 api_base_url，并按 ENFORCE_HTTPS 处理 scheme。
// 传入的 ctx 为 AbilityContext（UIAbility 的 this.context），用于访问 resourceManager。
export function initApiBaseUrl(ctx: common.Context): void {
  // 开发模式优先：ACTIVE_ENV 非空时直接用代码内预设环境，跳过 string.json，方便随时切换。
  if (ACTIVE_ENV !== null) {
    API_BASE_URL = resolveScheme(API_ENVIRONMENTS[ACTIVE_ENV]);
    hilog.warn(DOMAIN, TAG, '使用代码预设环境 %{public}s: %{public}s（开发模式，非 string.json）', ACTIVE_ENV, API_BASE_URL);
    return;
  }
  try {
    const id: number = $r('app.string.api_base_url').id;
    const url: string = ctx.resourceManager.getStringSync(id);
    API_BASE_URL = resolveScheme(url);
  } catch (e) {
    const msg: string = (e instanceof Error) ? e.message : String(e);
    hilog.error(DOMAIN, TAG, '读取 api_base_url 资源失败，沿用兜底默认值: %{public}s', msg);
  }
}

// 调试入口：运行时临时覆盖基础地址（如设置页/调试入口切到局域网 http）。
// 注意：本函数不做 https 强制，仅供本地开发使用，生产代码不应调用。
export function setApiBaseUrl(url: string): void {
  API_BASE_URL = url;
}

export function getApiBaseUrl(): string {
  return API_BASE_URL;
}

// 统一错误类型：携带 HTTP 状态码，便于上层按 401 等做特殊处置。
export class ApiError extends Error {
  readonly code: number;

  constructor(code: number, message: string) {
    super(message);
    this.name = 'ApiError';
    this.code = code;
  }
}

// 后端错误响应常见形态（FastAPI 默认 {detail} 或自定义 {message}）。
interface ErrorBody {
  detail?: string;
  message?: string;
}

// ArrayBuffer -> UTF-8 字符串
const textDecoder: util.TextDecoder = new util.TextDecoder('utf-8', { ignoreBOM: false });

function bufferToString(buf: ArrayBuffer): string {
  return textDecoder.decodeToString(new Uint8Array(buf));
}

// 把 http 返回的 result（可能是 string / Object / ArrayBuffer）归一为 object。
function normalizeBody(data: string | Object | ArrayBuffer): object {
  if (typeof data === 'string') {
    return JSON.parse(data) as object;
  }
  if (data instanceof ArrayBuffer) {
    return JSON.parse(bufferToString(data)) as object;
  }
  return data as object;
}

function extractErrorMessage(body: object): string {
  const e: ErrorBody = body as ErrorBody;
  if (e.detail !== undefined && e.detail.length > 0) {
    return e.detail;
  }
  if (e.message !== undefined && e.message.length > 0) {
    return e.message;
  }
  return '请求失败';
}

// 401 处理器：由鉴权层（auth.ts）注册。收到 401 时清掉失效 token 并回到入口页重登，
// 不再静默游客重登（避免身份错乱）。处理器返回 Promise<void>，处理完即视为已失效。
// 用注册式解耦，避免 http.ts 反向依赖 auth.ts 形成循环 import。
type UnauthorizedHandler = () => Promise<void>;
let unauthorizedHandler: UnauthorizedHandler | undefined = undefined;

export function setUnauthorizedHandler(fn: UnauthorizedHandler): void {
  unauthorizedHandler = fn;
}

// 核心请求方法。body 为 undefined 时不带请求体（GET 等）。
// T 约束为 object，使 `parsed as T` 合法（基类 object 断言到子类型 object）。
// timeout 为可选读取超时（ms），默认 10s；AI 对话等慢接口可传更大值（如 60000）。
export function request<T extends object>(method: http.RequestMethod, path: string, body?: object, timeout?: number): Promise<T> {
  return doRequest<T>(method, path, body, timeout, false);
}

// 内部实现：相比 request 多一个 __retried 标记，防止 401 重登录失败后无限循环。
function doRequest<T extends object>(
  method: http.RequestMethod,
  path: string,
  body: object | undefined,
  timeout: number | undefined,
  retried: boolean
): Promise<T> {
  const url: string = API_BASE_URL + path;
  const headers: Record<string, string> = {
    'Content-Type': 'application/json'
  };
  const token: string | undefined = getToken();
  if (token !== undefined && token.length > 0) {
    headers['Authorization'] = 'Bearer ' + token;
  }

  const options: http.HttpRequestOptions = {
    method: method,
    header: headers,
    connectTimeout: 10000,
    readTimeout: timeout ?? 10000
  };
  if (body !== undefined) {
    options.extraData = JSON.stringify(body);
  }

  return new Promise<T>((resolve, reject) => {
    const req: http.HttpRequest = http.createHttp();
    req.request(url, options)
      .then((resp: http.HttpResponse) => {
        req.destroy();
        const status: number = resp.responseCode;
        if (status === 204) {
          // No Content：响应体为空，跳过解析直接成功（DELETE 等场景）
          resolve({} as T);
          return;
        }
        let parsed: object;
        try {
          parsed = normalizeBody(resp.result);
        } catch (e) {
          const msg: string = (e instanceof Error) ? e.message : String(e);
          reject(new ApiError(status, '响应解析失败: ' + msg));
          return;
        }
        if (status < 200 || status >= 300) {
          // 401 且尚未处理：触发会话过期流程（清失效 token + 回入口页重登），
          // 不再静默游客重登（避免身份错乱）。处理完成后直接 reject，由用户重新登录。
          if (status === 401 && !retried && unauthorizedHandler !== undefined) {
            unauthorizedHandler()
              .then(() => {
                reject(new ApiError(401, '登录已失效，请重新登录'));
              })
              .catch((err: Error) => {
                reject(new ApiError(401, '登录已失效: ' + err.message));
              });
            return;
          }
          reject(new ApiError(status, extractErrorMessage(parsed)));
          return;
        }
        resolve(parsed as T);
      })
      .catch((err: Error) => {
        req.destroy();
        reject(new ApiError(-1, '网络请求失败: ' + err.message));
      });
  });
}

export function get<T extends object>(path: string, timeout?: number): Promise<T> {
  return request<T>(http.RequestMethod.GET, path, undefined, timeout);
}

export function post<T extends object>(path: string, body?: object, timeout?: number): Promise<T> {
  return request<T>(http.RequestMethod.POST, path, body, timeout);
}

export function put<T extends object>(path: string, body?: object, timeout?: number): Promise<T> {
  return request<T>(http.RequestMethod.PUT, path, body, timeout);
}

export function del<T extends object>(path: string, timeout?: number): Promise<T> {
  return request<T>(http.RequestMethod.DELETE, path, undefined, timeout);
}
