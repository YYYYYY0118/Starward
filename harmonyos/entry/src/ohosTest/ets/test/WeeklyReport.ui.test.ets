import { describe, it, expect, beforeAll } from '@ohos/hypium';
import { Want } from '@kit.AbilityKit';
import { Driver, ON, MatchPattern, abilityDelegatorRegistry } from '@kit.TestKit';

const ABILITY_NAME: string = 'EntryAbility';

// 等待启动 / 周报请求 / 卡片渲染的小工具
function delay(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(resolve, ms);
  });
}

// 端到端 UI 测试：通过 Want 参数强制"周一"，拉起主界面，断言周报弹窗出现且内容正确。
// 运行方式：DevEco → Run/Debug Configurations → Instrument Test → Module=entry
//           → 测试文件=WeeklyReport.ui.test.ets → Device=真机 / API13 模拟器 → Run。
// 注意：API 符号（Driver / ON / MatchPattern / abilityDelegatorRegistry）随 SDK 版本可能微调；
// 若 DevEco 报 TestKit 未导出某符号，按 API 13 文档从 @ohos.uitest / @ohos.abilityDelegatorRegistry 导入同名符号即可，断言意图不变。
export default function weeklyReportUiTest(): void {
  describe('WeeklyReportPopupE2E', () => {
    let driver: Driver;

    beforeAll(async () => {
      driver = await Driver.create();
    });

    it('popup_and_content_on_forced_monday', 0, async () => {
    // 1) 通过 Want 参数强制"周一"拉起主界面（同模块内拉起被测应用，见 EntryAbility.applyWeeklyForceFlag）
    const delegator = abilityDelegatorRegistry.getAbilityDelegator();
    const bundleName: string = abilityDelegatorRegistry.getArguments().bundleName;
    const want: Want = {
      bundleName: bundleName,
      // 同模块内拉起被测主应用（entry 的 EntryAbility），无需指定 moduleName
      abilityName: ABILITY_NAME,
        // 字符串 'true'（非布尔）避免 Want 跨进程序列化差异；EntryAbility 用 toString()==='true' 判断
        // mockData='true' → 切到 MockGoalRepository 本地种子（无后端也能生成确定性周报内容）
        parameters: { weeklyForceMonday: 'true', mockData: 'true' }
      };
      // 拉起被测应用；失败则抛出具体错误码便于定位（如 201=ability 未安装）
      interface ErrWithCode { code?: number; message: string; }
      await new Promise<void>((resolve: () => void, reject: (reason: Error) => void) => {
        delegator.startAbility(want, (err: Error): void => {
          if (err) {
            const e: ErrWithCode = err as ErrWithCode;
            reject(new Error(`startAbility failed (code=${e.code ?? '?'}): ${e.message}`));
          } else {
            resolve();
          }
        });
      });

      // 2) 等待启动 + 周报请求 + 卡片渲染
      await delay(3000);

      // 3) 断言周报卡片标题出现（=弹窗已弹出）。注意：sheet 真实标题为"本周目标进展与计划"，非"本周周报"
      const titleOn = ON.text('本周目标进展与计划', MatchPattern.CONTAINS);
      let titleText: string = '';
      try {
        const titleComp = await driver.findComponent(titleOn);
        titleText = await titleComp.getText();
      } catch (e) {
        expect(true).assertEqual(false); // 未找到周报标题 → 弹窗未出现，强制失败
        return;
      }
      expect(titleText).assertContain('本周目标进展与计划');

      // 4) 断言内容正确（Mock 模式确定基准：完成率 52 / 共 5 项目标 / 1 项偏离）
      //    坑修正：本 SDK 的 findComponents（复数）在【多匹配】或【零匹配】时都返回 null；
      //    而 ON.text 对【含空格】串还会零匹配。最稳做法：用 findComponent（单数）锚定一个
      //    【全局唯一、无空格】的子串（此处用 summary 前缀 '本周共'），再对该组件文本
      //    一次性断言三个关键点（summary 已同时含 52 / 项目标 / 项偏离）。
      const sumOn = ON.text('本周共', MatchPattern.CONTAINS);
      let summaryText: string = '';
      try {
        const sumComp = await driver.findComponent(sumOn);
        summaryText = await sumComp.getText();
      } catch (e) {
        expect(true).assertEqual(false); // summary 未渲染 → 内容缺失，强制失败
        return;
      }
      expect(summaryText).assertContain('52');      // 完成率 52
      expect(summaryText).assertContain('项目标');   // 共 5 项目标
      expect(summaryText).assertContain('项出现偏离');   // 1 项出现偏离（summary 文案，gaps 才是"项偏离"）
    });
  });
}
