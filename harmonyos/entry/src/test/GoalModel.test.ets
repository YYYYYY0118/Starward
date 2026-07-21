// Hypium 单元测试：models.buildGoalFromDraft（抽取草稿 → 前端 Goal 投影）
// 路径：entry/src/test/GoalModel.test.ets
// 运行：DevEco → Local Test（host 模式，无需模拟器/真机，可 CI）
// ⚠️ Hypium 用例名（describe/it 首参）必须是 [a-zA-Z][a-zA-Z0-9_.]* 的 ASCII 标识符，
//    中文/空格非法（报 00521002）。中文语义放注释，不要放用例名。
// ⚠️ ArkTS 禁用对象 spread（arkts-no-spread），断言逐字段比较，不整体 toEqual。
import { describe, it, expect, DEFAULT } from '@ohos/hypium';
import { buildGoalFromDraft } from '../main/ets/models';

export default function goalModelTest() {
  describe('buildGoalFromDraft', () => {
    // 基础默认：progress=0 / health=green / nextAction='' / 无里程碑
    it('basic_defaults', DEFAULT, () => {
      const g = buildGoalFromDraft({ title: '学画画', type: 'long' });
      expect(g.title).assertEqual('学画画');
      expect(g.type).assertEqual('long');
      expect(g.progress).assertEqual(0);
      expect(g.health).assertEqual('green');
      expect(g.nextAction).assertEqual('');
      expect(g.milestones === undefined).assertTrue();
    });

    // short 字段透传：dueDays / polaris / currentActions / start / end
    it('short_fields_passthrough', DEFAULT, () => {
      const g = buildGoalFromDraft({
        title: '读一本书',
        type: 'short',
        dueDays: 14,
        polaris: '读完三章',
        currentActions: ['读前3章', '做笔记'],
        startDate: '2026-07-01',
        endDate: '2026-07-14'
      });
      expect(g.type).assertEqual('short');
      expect(g.dueDays).assertEqual(14);
      expect(g.polaris).assertEqual('读完三章');
      const ca = g.currentActions;
      expect(ca !== undefined).assertTrue();
      if (ca !== undefined) {
        expect(ca.length).assertEqual(2);
        expect(ca[0]).assertEqual('读前3章');
        expect(ca[1]).assertEqual('做笔记');
      }
      expect(g.startDate).assertEqual('2026-07-01');
      expect(g.endDate).assertEqual('2026-07-14');
    });

    // 里程碑默认 todo、id 以 m 开头、title 透传
    it('milestones_default_todo', DEFAULT, () => {
      const g = buildGoalFromDraft({
        title: '转行',
        type: 'long',
        milestones: [{ title: 'M1 基础' }, { title: 'M2 进阶' }]
      });
      const ms = g.milestones;
      expect(ms !== undefined).assertTrue();
      if (ms !== undefined) {
        expect(ms.length).assertEqual(2);
        expect(ms[0].status).assertEqual('todo');
        expect(ms[0].id.startsWith('m')).assertTrue();
        expect(ms[0].title).assertEqual('M1 基础');
        expect(ms[1].title).assertEqual('M2 进阶');
      }
    });
  });
}
