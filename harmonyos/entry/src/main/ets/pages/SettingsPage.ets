// 我的页（F7 人设 / 主题材质 / 见证人 / 收星提醒 / 星徽册 / 数据导出等入口）
// 当前阶段：基础 UI 框架（mock 数据填充，交互逻辑与后端后续阶段填充）
import {
  themeTokens,
  uiTokens
} from '../theme';
import { goalRepository } from '../data/GoalRepository';
import { Goal } from '../models';
import { AppCard } from '../components/AppCard';
import { EntryRow } from '../components/EntryRow';
import { promptAction, window } from '@kit.ArkUI';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { getStatusBarHeight } from '../utils/systemBar';

@Component
export struct SettingsPage {
  @StorageLink('persona')
  persona: string = 'gentle'; // 'gentle' 温和陪伴 / 'strict' 严格教练
  @StorageLink('theme')
  theme: string = 'liquid';
  @StorageLink('starReminderTime')
  starReminderTime: string = '21:00';
  @State statusBarH: number = 0; // 顶部状态栏高度(vp)，全屏沉浸下用于把顶部标题下移到状态栏正下方

  aboutToAppear(): void {
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      this.statusBarH = getStatusBarHeight(win);
    }).catch(() => {});
  }

  // 占位入口的统一反馈（交互阶段再接真实逻辑）
  showTodo(feature: string): void {
    promptAction.showDialog({
      title: feature,
      message: '基础框架已搭好，交互逻辑将在后续阶段填充。',
      buttons: [{ text: '知道了', color: '#6B6B6B' }]
    });
  }

  // 清空所有会话记录和目标（开发/测试辅助，二次确认后执行）
  clearAllData(): void {
    promptAction.showDialog({
      title: '清空所有数据',
      message: '将永久删除所有会话记录和目标，此操作不可撤销。',
      buttons: [
        { text: '取消', color: '#6B6B6B' },
        { text: '清空', color: '#FF3B30' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      if (result.index !== 1) return;
      // 并行删除所有目标
      const goals: ReadonlyArray<Goal> = goalRepository.getGoals();
      const tasks: Promise<void>[] = [];
      for (let i = 0; i < goals.length; i++) {
        tasks.push(goalRepository.deleteGoal(goals[i].id));
      }
      Promise.all(tasks).then(() => {
        // 清空聊天记录
        const ctx: common.Context = getContext(this) as common.Context;
        return preferences.getPreferences(ctx, 'goalkeeper');
      }).then((pref: preferences.Preferences) => {
        pref.put('chat_messages', '[]');
        return pref.flush();
      }).then(() => {
        promptAction.showToast({ message: '已清空所有数据' });
      }).catch(() => {
        promptAction.showToast({ message: '清空失败，请重试' });
      });
    });
  }

  @Builder
  sectionHeader(title: string) {
    Text(title)
      .fontSize(15)
      .fontWeight(FontWeight.Medium)
      .fontColor(themeTokens(this.theme).textSecondary)
      .alignSelf(ItemAlign.Start)
  }

  // AI 人设双胶囊按钮（左星标/右表情）
  @Builder
  personaButton(label: string, key: string) {
    Text(label)
      .fontSize(14)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.persona === key
        ? (this.theme === 'dark' ? '#000000' : '#FFFFFF')
        : themeTokens(this.theme).textSecondary)
      .padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .backgroundColor(this.persona === key
        ? (this.theme === 'dark' ? '#FFFFFF' : '#1C1C1E')
        : (this.theme === 'dark' ? 'rgba(255,255,255,0.12)' : '#F2F2F7'))
      .border({
        width: uiTokens.optionBorderWidth,
        color: this.persona === key
          ? (this.theme === 'dark' ? uiTokens.selectedBorderDark : uiTokens.selectedBorderLight)
          : (this.theme === 'dark' ? uiTokens.optionBorderDark : uiTokens.optionBorderLight)
      })
      .borderRadius(uiTokens.pillRadius)
      .onClick(() => {
        this.persona = key;
      })
  }

  // 收星提醒时刻胶囊
  @Builder
  timeButton(label: string) {
    Text(label)
      .fontSize(14)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.starReminderTime === label
        ? (this.theme === 'dark' ? '#000000' : '#FFFFFF')
        : themeTokens(this.theme).textSecondary)
      .padding({ left: 20, right: 20, top: 8, bottom: 8 })
      .backgroundColor(this.starReminderTime === label
        ? (this.theme === 'dark' ? '#FFFFFF' : '#1C1C1E')
        : (this.theme === 'dark' ? 'rgba(255,255,255,0.12)' : '#F2F2F7'))
      .borderRadius(uiTokens.pillRadius)
      .onClick(() => {
        this.starReminderTime = label;
      })
  }

  // 外观主题网格卡片
  @Builder
  themeCard(label: string, key: string, dotColor: string) {
    Row({ space: 10 }) {
      Circle()
        .width(16)
        .height(16)
        .fill(dotColor)
      Text(label)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.theme === key
          ? (this.theme === 'dark' ? '#000000' : '#FFFFFF')
          : themeTokens(this.theme).textPrimary)
        .layoutWeight(1)
    }
    .layoutWeight(1)
      .padding({ left: 12, right: 12, top: 14, bottom: 14 })
      .backgroundColor(this.theme === key
        ? (this.theme === 'dark' ? '#FFFFFF' : '#1C1C1E')
        : (this.theme === 'dark' ? 'rgba(255,255,255,0.12)' : '#F7F7F9'))
      .border({
        width: uiTokens.optionBorderWidth,
        color: this.theme === key
          ? (this.theme === 'dark' ? uiTokens.selectedBorderDark : uiTokens.selectedBorderLight)
          : (this.theme === 'dark' ? uiTokens.optionBorderDark : uiTokens.optionBorderLight)
      })
      .borderRadius(uiTokens.optionRadius)
      .onClick(() => {
      this.theme = key;
    })
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        // 头部：仅「我的」标题
        Row() {
          Text('我的')
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor(themeTokens(this.theme).textPrimary)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: this.statusBarH })
        .alignItems(VerticalAlign.Center)

        // AI 人设（F7）：左侧表情，右侧标题 + 双胶囊
        AppCard() {
        Column({ space: 12 }) {
          Row({ space: 16 }) {
            Text(this.persona === 'gentle' ? '😊' : '🧐')
              .fontSize(44)
            Column({ space: 8 }) {
              Text('AI 人设 · 只影响话术')
                .fontSize(14)
                .fontColor(themeTokens(this.theme).textSecondary)
              Row({ space: 8 }) {
                this.personaButton('温和陪伴', 'gentle')
                this.personaButton('严格教练', 'strict')
              }
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
        }
        }

        // 主题材质（v2 四套，真实切换，2×2 网格）
        AppCard() {
        Column({ space: 12 }) {
          this.sectionHeader('外观主题')
          Row({ space: 12 }) {
            this.themeCard('精致纸本', 'paper', '#F0E6D6')
            this.themeCard('液态玻璃', 'liquid', '#E0F0FA')
          }
          .width('100%')
          Row({ space: 12 }) {
            this.themeCard('暖调玻璃', 'warm', '#F5E6D3')
            this.themeCard('暗黑', 'dark', '#2A2A3E')
          }
          .width('100%')
        }
        }

        // 见证人（F10.2）：无数据态
        AppCard() {
        Column({ space: 12 }) {
          Row() {
            Text('见证人')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(themeTokens(this.theme).textPrimary)
            Text('未邀请')
              .fontSize(12)
              .fontColor(themeTokens(this.theme).textTertiary)
          }
          .width('100%')
          .justifyContent(FlexAlign.SpaceBetween)

          Text('TA 只在里程碑、完成、停滞 7 天三个时刻收到消息，不能聊天。')
            .fontSize(13)
            .fontColor(themeTokens(this.theme).textSecondary)
            .lineHeight(19)
            .alignSelf(ItemAlign.Start)

          Text('为「报告冲刺」邀请')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .padding({ left: 20, right: 20, top: 11, bottom: 11 })
            .backgroundColor('#1C1C1E')
            .borderRadius(uiTokens.pillRadius)
            .onClick(() => {
              this.showTodo('邀请见证人');
            })
            .alignSelf(ItemAlign.Start)
        }
        }

        // 收星提醒时刻（独立卡片）
        AppCard() {
        Column({ space: 10 }) {
          Text('收星提醒时刻 · 每日至多 1 条')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(themeTokens(this.theme).textPrimary)
            .alignSelf(ItemAlign.Start)
          Row({ space: 8 }) {
            ForEach(goalRepository.getReminderOptions().slice(), (t: string) => {
              this.timeButton(t);
            }, (t: string) => t)
          }
          .alignSelf(ItemAlign.Start)
        }
        }


        // 星徽册 / 关于 / 隐私（合并卡片）
        AppCard({ pad: 0 }) {
        Column({ space: 0 }) {
          EntryRow({ title: '星徽册', rightText: `${goalRepository.getAllBadges().length} 枚`, onClickRow: () => this.showTodo('星徽册') })

          Divider()
            .strokeWidth(uiTokens.dividerWidth)
            .color(this.theme === 'dark' ? uiTokens.dividerColorDark : uiTokens.dividerColorLight)
            .width('100%')

          EntryRow({ title: '关于北极星', onClickRow: () => this.showTodo('关于北极星') })

          Divider()
            .strokeWidth(uiTokens.dividerWidth)
            .color(this.theme === 'dark' ? uiTokens.dividerColorDark : uiTokens.dividerColorLight)
            .width('100%')

          EntryRow({ title: '隐私与加密', onClickRow: () => this.showTodo('隐私与加密') })
        }
        }

        // 清空数据（开发/测试辅助）
        AppCard({ pad: 0 }) {
        Column({ space: 0 }) {
          EntryRow({ title: '清空会话与目标', onClickRow: () => this.clearAllData() })
        }
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 24 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.TopStart)
    .radialGradient({
      center: ['38%', '26%'],
      radius: '90%',
      colors: themeTokens(this.theme).bgColors
    })
    .backgroundImage(this.theme === 'liquid' ? $r('app.media.glass_bg') : $r('app.media.transparent'))
    .backgroundImageSize(ImageSize.Cover)
    .expandSafeArea()
  }
}
