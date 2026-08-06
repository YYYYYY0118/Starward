// 今日打卡状态管理：内存 Map 为源真相，preferences 落盘（与后端无关的前端本地行为）。
// 用单个 key(checkin_state) 存储整个 Map 的 JSON 数组，规避 getAll() 返回 Object 无法遍历 + obj[key] 索引禁用。
// 自包含模块：仅依赖 models + ArkData preferences，不依赖任何 Repository，可独立复用。
//
// 按天隔离（方案 Y 真机反馈修复②）：内存 key 为 `${goalId}@${今天}`，跨天自动区分——
// 昨天打卡的"完成"今天打开不再高亮，符合"日检视"每天重置的语义。对外 get/set 签名不变。
import { TodayStatus } from '../models';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const PREF_NAME: string = 'starward';

// 本地日期（YYYY-MM-DD），用于打卡状态按天隔离：今天未打卡时默认不高亮。
function todayStr(): string {
  const d: Date = new Date();
  const m: string = String(d.getMonth() + 1).padStart(2, '0');
  const day: string = String(d.getDate()).padStart(2, '0');
  return `${d.getFullYear()}-${m}-${day}`;
}

// 内存 Map key：goalId + 当天日期，跨天自动区分（昨天打卡不影响今天高亮）。
function todayKey(goalId: string): string {
  return `${goalId}@${todayStr()}`;
}

interface CheckinRecord {
  goalId: string;
  status: TodayStatus;
  date: string;
}

export class TodayStatusStore {
  private _pref: preferences.Preferences | undefined = undefined;
  private _todayStatus: Map<string, TodayStatus> = new Map<string, TodayStatus>();

  // onReady：今日状态从 preferences 恢复完成后回调（成功或失败都触发，确保仓库能据此翻正 todayStatusVersion 并重新发布快照）
  init(context: common.Context, onReady?: () => void): void {
    if (this._pref !== undefined) {
      onReady?.();
      return; // 仅首次生效
    }
    // getPreferences 是异步的（返回 Promise<Preferences>），必须在 .then 内取实例
    preferences.getPreferences(context, PREF_NAME)
      .then((pref: preferences.Preferences) => {
        this._pref = pref;
        const raw: string = pref.getSync('checkin_state', '[]') as string;
        this.restore(raw);
        if (onReady !== undefined) {
          onReady();
        }
      })
      .catch(() => {
        // 首次无数据或读取失败：忽略，使用内存默认值；仍通知就绪（无状态=未打卡，卡片展开）
        if (onReady !== undefined) {
          onReady();
        }
      });
  }

  private restore(raw: string): void {
    if (raw.length === 0) {
      return;
    }
    const parsed: CheckinRecord[] = JSON.parse(raw) as CheckinRecord[];
    const today: string = todayStr();
    for (const rec of parsed) {
      // 仅载入今天的记录（跨天自动隔离）；旧格式缺 date 视为历史，丢弃以符合日检视语义
      if (rec.date === today) {
        this._todayStatus.set(todayKey(rec.goalId), rec.status);
      }
    }
  }

  get(goalId: string): TodayStatus {
    return this._todayStatus.get(todayKey(goalId)) ?? 'none';
  }

  set(goalId: string, status: TodayStatus): void {
    this._todayStatus.set(todayKey(goalId), status);
    if (this._pref !== undefined) {
      const today: string = todayStr();
      const arr: CheckinRecord[] = [];
      this._todayStatus.forEach((st: TodayStatus, key: string) => {
        const parts: string[] = key.split('@');
        const gid: string = parts[0];
        // 用 key 中该记录自身的真实日期，避免 set 时把所有历史记录统一刷成"今天"而污染历史
        const d: string = parts.length > 1 ? parts[1] : today;
        const rec: CheckinRecord = { goalId: gid, status: st, date: d };
        arr.push(rec);
      });
      const payload: string = JSON.stringify(arr);
      this._pref.put('checkin_state', payload)
        .then(() => {
          this._pref?.flush();
        })
        .catch(() => {});
    }
  }
}
