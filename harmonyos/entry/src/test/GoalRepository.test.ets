// Hypium 单元测试：GoalRepository 今日打卡状态
// 路径：entry/src/test/GoalRepository.test.ets
// 运行：DevEco → Local Test（host 模式，无需模拟器/真机，可 CI）
// 本用例只覆盖仓库内存态读写；持久化（@ohos.data.preferences）需 AbilityContext，
// 由应用在设备上运行时经 EntryAbility.init 触发，不在纯单测范围。
// ⚠️ Hypium 用例名（describe/it 首参）必须是 [a-zA-Z][a-zA-Z0-9_.]* 的 ASCII 标识符，
//    中文/空格非法（报 00521002）。中文语义放注释，不要放用例名。
// ⚠️ Hypium 的 it 须 3 参：it(name, filter, fn)，filter 传 DEFAULT。
import { describe, it, expect, DEFAULT } from '@ohos/hypium';
import { goalRepository } from '../main/ets/data/GoalRepository';

export default function goalRepositoryTest() {
  describe('GoalRepository_Checkin', () => {
    // 未打卡目标默认 none
    it('checkin_default_none', DEFAULT, () => {
      expect(goalRepository.getTodayStatus('__never_exist__')).assertEqual('none');
    });

    // setTodayStatus 后 getTodayStatus 一致
    it('checkin_set_then_get_consistent', DEFAULT, () => {
      goalRepository.setTodayStatus('g1', 'done');
      expect(goalRepository.getTodayStatus('g1')).assertEqual('done');
    });

    // 覆盖写入返回最新值
    it('checkin_overwrite_returns_latest', DEFAULT, () => {
      goalRepository.setTodayStatus('g2', 'partial');
      expect(goalRepository.getTodayStatus('g2')).assertEqual('partial');
      goalRepository.setTodayStatus('g2', 'skipped');
      expect(goalRepository.getTodayStatus('g2')).assertEqual('skipped');
    });

    // 不同目标独立存储
    it('checkin_independent_per_goal', DEFAULT, () => {
      goalRepository.setTodayStatus('g3', 'done');
      expect(goalRepository.getTodayStatus('g3')).assertEqual('done');
      expect(goalRepository.getTodayStatus('g4')).assertEqual('none');
    });
  });
}
