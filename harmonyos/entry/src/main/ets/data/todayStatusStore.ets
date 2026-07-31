// 今日打卡状态管理：内存 Map 为源真相，preferences 落盘（与后端无关的前端本地行为）。
// 用单个 key(checkin_state) 存储整个 Map 的 JSON 数组，规避 getAll() 返回 Object 无法遍历 + obj[key] 索引禁用。
// 自包含模块：仅依赖 models + ArkData preferences，不依赖任何 Repository，可独立复用。
import { TodayStatus } from '../models';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const PREF_NAME: string = 'starward';

interface CheckinRecord {
  goalId: string;
  status: TodayStatus;
}

export class TodayStatusStore {
  private _pref: preferences.Preferences | undefined = undefined;
  private _todayStatus: Map<string, TodayStatus> = new Map<string, TodayStatus>();

  init(context: common.Context): void {
    if (this._pref !== undefined) {
      return; // 仅首次生效
    }
    // getPreferences 是异步的（返回 Promise<Preferences>），必须在 .then 内取实例
    preferences.getPreferences(context, PREF_NAME)
      .then((pref: preferences.Preferences) => {
        this._pref = pref;
        const raw: string = pref.getSync('checkin_state', '[]') as string;
        this.restore(raw);
      })
      .catch(() => {
        // 首次无数据或读取失败：忽略，使用内存默认值
      });
  }

  private restore(raw: string): void {
    if (raw.length === 0) {
      return;
    }
    const parsed: CheckinRecord[] = JSON.parse(raw) as CheckinRecord[];
    for (const rec of parsed) {
      this._todayStatus.set(rec.goalId, rec.status);
    }
  }

  get(goalId: string): TodayStatus {
    return this._todayStatus.get(goalId) ?? 'none';
  }

  set(goalId: string, status: TodayStatus): void {
    this._todayStatus.set(goalId, status);
    if (this._pref !== undefined) {
      const arr: CheckinRecord[] = [];
      this._todayStatus.forEach((st: TodayStatus, gid: string) => {
        const rec: CheckinRecord = { goalId: gid, status: st };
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
