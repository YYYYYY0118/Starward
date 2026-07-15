// Hypium 单元测试：GoalRepository 今日打卡状态（C2）
// 路径：entry/src/test/GoalRepository.test.ets
// 运行：DevEco → ArkTS Unit Test（需模拟器/真机）。
// 本用例只覆盖仓库内存态读写；持久化（@ohos.data.preferences）需 AbilityContext，
// 由应用在设备上运行时经 EntryAbility.init 触发，不在纯单测范围。
import { describe, it, expect } from '@ohos/hypium';
import { goalRepository } from '../main/ets/data/GoalRepository';

export default function goalRepositoryTest() {
  describe('GoalRepository 打卡状态', () => {
    it('未打卡目标默认 none', () => {
      expect(goalRepository.getTodayStatus('__never_exist__')).assertEqual('none');
    });

    it('setTodayStatus 后 getTodayStatus 一致', () => {
      goalRepository.setTodayStatus('g1', 'done');
      expect(goalRepository.getTodayStatus('g1')).assertEqual('done');
    });

    it('覆盖写入返回最新值', () => {
      goalRepository.setTodayStatus('g2', 'partial');
      expect(goalRepository.getTodayStatus('g2')).assertEqual('partial');
      goalRepository.setTodayStatus('g2', 'skipped');
      expect(goalRepository.getTodayStatus('g2')).assertEqual('skipped');
    });

    it('不同目标独立存储', () => {
      goalRepository.setTodayStatus('g3', 'done');
      expect(goalRepository.getTodayStatus('g3')).assertEqual('done');
      expect(goalRepository.getTodayStatus('g4')).assertEqual('none');
    });
  });
}
