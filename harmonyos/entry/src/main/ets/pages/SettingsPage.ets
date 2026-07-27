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
import { logout } from '../data/auth';
import { post } from '../data/http';
import { promptAction, window } from '@kit.ArkUI';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { getStatusBarHeight } from '../utils/systemBar';

// 头像：一颗星星（与吉祥物一致的品牌金色，纯展示固定昵称头像）
const STAR_AVATAR_PATH: string =
  'M12 2 L15.09 8.26 L22 9.27 L17 14.14 L18.18 21.02 L12 17.77 L5.82 21.02 L7 14.14 L2 9.27 L8.91 8.26 Z';

@Component
export struct SettingsPage {
  @StorageLink('persona')
  persona: string = 'gentle'; // 'gentle' 温和陪伴 / 'strict' 严格教练
  @StorageLink('theme')
  theme: string = 'liquid';
  @StorageLink('starReminderTime')
  starReminderTime: string = '21:00';
  @StorageLink('calendarReadAuth')
  calendarReadAuth: boolean = false; // 日历观测·只读授权开关（确认卡读取本地日历，只匹配行动关键词）
  @State statusBarH: number = 0; // 顶部状态栏高度(vp)，全屏沉浸下用于把顶部标题下移到状态栏正下方
  @State hwNickname: string = ''; // 华为账号昵称（登录后从授权响应保存，覆盖默认「摘星人」）
  @State hwAvatar: string = '';   // 华为账号头像 URI（同上）

  aboutToAppear(): void {
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      this.statusBarH = getStatusBarHeight(win);
    }).catch(() => {});
    // 读取华为账号昵称/头像（若已登录），用于覆盖默认展示
    const ctx: common.Context = getContext(this) as common.Context;
    preferences.getPreferences(ctx, 'starward').then((pref: preferences.Preferences) => {
      this.hwNickname = pref.getSync('hw_nickname', '') as string;
      this.hwAvatar = pref.getSync('hw_avatar', '') as string;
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
  // 改为调用后端 /api/dev/clear 真正删除持久化数据（会话+目标+记忆/周报/聊天日志，
  // 保留 park/alert/witness 等产品数据），成功后同步清前端内存缓存与本地聊天记录。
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
      post<object>('/api/dev/clear', { scope: 'conversations_goals_memories' })
        .then(() => {
          // 后端已清空：同步置空前内存缓存（目标卡消失）
          goalRepository.clearLocal();
          // 清空本地聊天记录（preferences 持久化的会话气泡）
          const ctx: common.Context = getContext(this) as common.Context;
          return preferences.getPreferences(ctx, 'starward');
        })
        .then((pref: preferences.Preferences) => {
          pref.put('chat_messages', '[]');
          return pref.flush();
        })
        .then(() => {
          // 发跨页信号：通知常驻的 ChatPage 把内存 messages 同步置空（Tab 页不重建，
          // aboutToAppear 不会因切 Tab 重跑，否则旧记录仍会被当 history 发给后端）。
          // 用 Date.now() 保证每次值不同，稳定触发对端 @Watch。
          AppStorage.setOrCreate('chatClearedSignal', Date.now());
          promptAction.showToast({ message: '已清空所有数据' });
        })
        .catch(() => {
          promptAction.showToast({ message: '清空失败，请重试' });
        });
    });
  }

  // 退出登录（方案 B：清本地 token + 取消华为授权 + 重置引导态）。
  // 二次确认后调 auth.logout()，引导页重弹由 Index 监听 AppStorage 'needOnboarding' 完成。
  logoutAccount(): void {
    promptAction.showDialog({
      title: '退出登录',
      message: '将清除本地登录态，并解除本机与华为账号的授权（下次登录需重新授权）。',
      buttons: [
        { text: '取消', color: '#6B6B6B' },
        { text: '退出', color: '#FF3B30' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      if (result.index !== 1) {
        return;
      }
      logout()
        .then(() => {
          promptAction.showToast({ message: '已退出登录' });
        })
        .catch(() => {
          promptAction.showToast({ message: '退出失败，请重试' });
        });
    });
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

  // 收星提醒时刻胶囊（设计图：更宽更圆的选项，选中深色底白字、未选中浅底灰字）
  @Builder
  timeButton(label: string) {
    Text(label)
      .fontSize(15)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.starReminderTime === label
        ? (this.theme === 'dark' ? '#000000' : '#FFFFFF')
        : themeTokens(this.theme).textSecondary)
      .padding({ left: 26, right: 26, top: 10, bottom: 10 })
      .backgroundColor(this.starReminderTime === label
        ? (this.theme === 'dark' ? '#FFFFFF' : '#1C1C1E')
        : (this.theme === 'dark' ? 'rgba(255,255,255,0.12)' : '#F2F2F7'))
      .borderRadius(uiTokens.pillRadius)
      .onClick(() => {
        this.starReminderTime = label;
      })
  }

  // 外观主题色板（小圆点，选中显环形描边），单行紧凑
  @Builder
  themeSwatch(key: string, dotColor: string) {
    Stack({ alignContent: Alignment.Center }) {
      Circle()
        .width(34)
        .height(34)
        .fill(this.theme === key
          ? (this.theme === 'dark' ? '#FFFFFF' : '#1C1C1E')
          : Color.Transparent)
      Circle()
        .width(26)
        .height(26)
        .fill(dotColor)
    }
    .onClick(() => {
      this.theme = key;
    })
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        // 头部：头像 + 昵称。未登录显示默认星星头像 + 「亲爱的摘星人」；
        // 华为账号登录后用授权响应中的昵称/头像覆盖（本地偏好 hw_nickname/hw_avatar）。
        Row({ space: 14 }) {
          if (this.hwAvatar && this.hwAvatar.length > 0) {
            Image(this.hwAvatar)
              .width(56)
              .height(56)
              .borderRadius(28)
              .objectFit(ImageFit.Cover)
          } else {
            Stack({ alignContent: Alignment.Center }) {
              Circle()
                .width(56)
                .height(56)
                .fill('#E7BE5E')
              Path({ width: 30, height: 30, commands: STAR_AVATAR_PATH })
                .fill('#FFF7E0')
            }
          }
          Column({ space: 4 }) {
            Text(this.hwNickname && this.hwNickname.length > 0 ? this.hwNickname : '亲爱的摘星人')
              .fontSize(19)
              .fontWeight(FontWeight.Bold)
              .fontColor(themeTokens(this.theme).textPrimary)
            Text('摘星人')
              .fontSize(12)
              .fontColor(themeTokens(this.theme).textSecondary)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: this.statusBarH, bottom: 4 })
        .alignItems(VerticalAlign.Center)

        // AI 人设（F7）：单行紧凑，左侧标题 + 右侧双胶囊
        AppCard() {
          Row({ space: 10 }) {
            Text('AI 人设')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(themeTokens(this.theme).textPrimary)
              .layoutWeight(1)
              .alignSelf(ItemAlign.Center)
            this.personaButton('温和陪伴', 'gentle')
            this.personaButton('严格教练', 'strict')
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }

        // 外观主题（v2 四套，真实切换，单行色板）
        AppCard() {
          Row({ space: 12 }) {
            Text('外观主题')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(themeTokens(this.theme).textPrimary)
              .layoutWeight(1)
              .alignSelf(ItemAlign.Center)
            this.themeSwatch('paper', '#F0E6D6')
            this.themeSwatch('liquid', '#E0F0FA')
            this.themeSwatch('warm', '#F5E6D3')
            this.themeSwatch('dark', '#2A2A3E')
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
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

        // 日历观测·只读授权
        AppCard() {
        Column({ space: 10 }) {
          Row({ space: 12 }) {
            Text('日历观测·只读授权')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(themeTokens(this.theme).textPrimary)
              .layoutWeight(1)
              .alignSelf(ItemAlign.Center)
            Toggle({ type: ToggleType.Switch, isOn: this.calendarReadAuth })
              .selectedColor('#C9963B')
              .switchPointColor('#FFFFFF')
              .width(48)
              .height(28)
              .onChange((isOn: boolean) => {
                this.calendarReadAuth = isOn;
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Text('只匹配行动清单内的关键词，其余日程一律忽略。确认卡每天至多 1 张，随收星时刻出现；内容不上传不存储。')
            .fontSize(12)
            .fontColor(themeTokens(this.theme).textTertiary)
            .lineHeight(18)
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

        // 桌面组件入口
        AppCard({ pad: 0 }) {
          Column({ space: 0 }) {
            EntryRow({ title: '桌面组件', onClickRow: () => this.showTodo('桌面组件') })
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

        // 退出登录（方案 B：清本地 + 取消华为授权；红色醒目）
        AppCard({ pad: 0 }) {
          Column({ space: 0 }) {
            EntryRow({ title: '退出登录', titleColor: '#FF3B30', onClickRow: () => this.logoutAccount() })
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
