// 对话页（F1 创建 / F2 打开即达 / F4 纠偏 / 周检视 的统一入口，对齐手机版 2a/2c/2d/2e）
import { ChatMessage, DraftStep, themeTokens, uiTokens, Goal, Health, TodayStatus, TodayTask } from '../models';
import { healthColor, capsuleHealthColor, goalStatusText, formatDueDays, SUCCESS_GREEN } from '../utils/goalLogic';
import { goalRepository } from '../data/GoalRepository';
import { KeyboardAvoidMode, window } from '@kit.ArkUI';


// 主题材质中文映射 + 颜色圆点
function themeLabel(t: string): string {
  switch (t) {
    case 'warm': return '暖调玻璃';
    case 'dark': return '暗黑';
    case 'paper': return '精致纸本';
    default: return '液态玻璃';
  }
}

function themeDot(t: string): string {
  switch (t) {
    case 'warm': return '#F7C97E';
    case 'dark': return '#1D1D1F';
    case 'paper': return '#F5F0E8';
    default: return '#AECBFA';
  }
}

@Component
export struct ChatPage {
  @State messages: ChatMessage[] = [];
  @State input: string = '';
  @State inputBottom: number = 12; // 输入区底部 margin(vp)：键盘弹起时动态顶到键盘上方，收起为 12
  @StorageLink('theme')
  theme: string = 'liquid';
  @State dateTimeStr: string = '';
  @State statusIndex: number = 0;
  @State checkInIndex: number = 0; // 今日打卡卡片当前展示的计划索引
  @State checkInTick: number = 0; // C2：打卡状态迁入仓库后，用 tick 作为响应式刷新信号（源真相在 goalRepository）
  private checkInUnsub: (() => void) | null = null; // C2：仓库订阅注销句柄
  private dateTimer: number = -1;
  private statusTimer: number = -1;
  private keyboardHandler: (height: number) => void = () => {};
  private mainWindow: window.Window | null = null;
  private navSafeHeight: number = 0; // 底部导航手势条安全区高度(vp)，键盘高度含此区，需扣除
  private static readonly TAB_BAR_H: number = 50; // Index TabBar 内容高(vp)，输入区在其上方须一并扣除

  aboutToAppear(): void {
    // 接管键盘避让：关闭系统自动避让（NONE），由页面监听键盘高度动态把底部输入区顶到键盘上方，
    // 避免系统 OFFSET/RESIZE 把底部 TabBar 固定底栏一起上移后压住输入区
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.NONE);
    this.keyboardHandler = (height: number): void => {
      // keyboardHeightChange 回调 height 单位是 px，须 px2vp 换算成 vp（否则高密度屏放大数倍，输入框飞到页顶）；
      // 输入区在 TabContent 内容区底部（已在 TabBar 之上），键盘高度从屏幕最底算，故再扣 TabBar(50vp)+底部安全区
      const raw: number = height > 0 ? px2vp(height) - ChatPage.TAB_BAR_H - this.navSafeHeight : 12;
      const target: number = raw > 12 ? raw : 12;
      // 平滑过渡，避免直接赋值造成的跳动
      this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseOut }, () => {
        this.inputBottom = target;
      });
    };
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      this.mainWindow = win;
      const area: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      this.navSafeHeight = px2vp(area.bottomRect.height);
      win.on('keyboardHeightChange', this.keyboardHandler);
    });
    this.updateTime();
    this.dateTimer = setInterval(() => this.updateTime(), 60000);
    this.statusTimer = setInterval(() => this.rotateStatus(), 3000);
    // C2：订阅仓库打卡变更，触发本页重渲染（仓库为单例源真相，切 Tab 不再丢失状态）
    this.checkInUnsub = goalRepository.subscribe(() => {
      this.checkInTick++; // 作为响应式信号；currentTodayStatus 读取时依赖此值
    });
  }

  aboutToDisappear(): void {
    if (this.dateTimer !== -1) {
      clearInterval(this.dateTimer);
      this.dateTimer = -1;
    }
    if (this.statusTimer !== -1) {
      clearInterval(this.statusTimer);
      this.statusTimer = -1;
    }
    if (this.mainWindow) {
      this.mainWindow.off('keyboardHeightChange', this.keyboardHandler);
      this.mainWindow = null;
    }
    if (this.checkInUnsub) {
      this.checkInUnsub();
      this.checkInUnsub = null;
    }
  }

  rotateStatus(): void {
    this.statusIndex = (this.statusIndex + 1) % goalRepository.getGoals().length;
  }

  // 上下滑动切换今日打卡卡片
  swipeCheckIn(dir: number): void {
    const next: number = this.checkInIndex + dir;
    if (next >= 0 && next < goalRepository.getGoals().length) {
      this.checkInIndex = next;
    }
  }

  // 读取某计划的今日打卡状态（源真相在仓库；checkInTick 仅用于建立响应式依赖）
  currentTodayStatus(gid: string): TodayStatus {
    // 依赖 checkInTick：仓库经 subscribe 刷新 tick 后，本页重渲染并从此重读仓库
    if (this.checkInTick < 0) {
      return 'none';
    }
    return goalRepository.getTodayStatus(gid);
  }

  // 设置今日打卡状态：写入仓库（仓库负责持久化 + 经 subscribe 通知本页刷新）
  setTodayStatus(gid: string, status: TodayStatus): void {
    goalRepository.setTodayStatus(gid, status);
  }

  // 当前打卡计划（注意：用方法而非 getter——ArkUI @Builder 内访问自定义 getter 首帧会返回
  // undefined 导致闪退；方法调用稳定。checkInIndex 变化仍响应式，因方法内读取 @State）
  getCheckInGoal(): Goal {
    return goalRepository.getGoals()[this.checkInIndex] ?? goalRepository.getGoals()[0];
  }

  // 当前打卡计划的今日任务
  getCheckInTask(): TodayTask | undefined {
    return this.getCheckInGoal()?.todayTask;
  }

  // 选项索引映射为今日状态
  optionStatus(idx: number): TodayStatus {
    return idx === 0 ? 'done' : idx === 1 ? 'partial' : 'skipped';
  }

  updateTime(): void {
    const d = new Date();
    const mm = (d.getMonth() + 1).toString().padStart(2, '0');
    const dd = d.getDate().toString().padStart(2, '0');
    const w = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'][d.getDay()];
    const hh = d.getHours().toString().padStart(2, '0');
    const min = d.getMinutes().toString().padStart(2, '0');
    this.dateTimeStr = `${mm}·${dd} ${w} · ${hh}:${min}`;
  }

  // 今日打卡卡片（日检视）：上下滑动切换计划，点击按钮设置今日进度
  @Builder
  checkInCard() {
    Column({ space: 16 }) {
      // 顶部标签行：日检视 · 目标名 · 连续 N 天
      Row({ space: 8 }) {
        Text('日检视')
          .fontSize(12)
          .fontColor('#8C6D36')
        Text('·')
          .fontSize(12)
          .fontColor('#B8A47D')
        Text(this.getCheckInGoal().title)
          .fontSize(12)
          .fontColor('#8C6D36')
        Text('·')
          .fontSize(12)
          .fontColor('#B8A47D')
        Text(`连续 ${this.getCheckInTask()?.streakDays ?? 0} 天`)
          .fontSize(12)
          .fontColor(SUCCESS_GREEN)
      }
      .width('100%')

      // 标题 + 表情星
      Row({ space: 8 }) {
        Column({ space: 4 }) {
          Text(`${this.getCheckInTask()?.title ?? '今日任务'}。`)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(themeTokens(this.theme).isDark ? themeTokens(this.theme).textPrimary : '#2B2620')
            .lineHeight(30)
          Text(this.getCheckInTask()?.question ?? '完成了吗？')
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(themeTokens(this.theme).isDark ? themeTokens(this.theme).textPrimary : '#2B2620')
            .lineHeight(30)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Image($r('app.media.star_face'))
          .width(56)
          .height(56)
          .objectFit(ImageFit.Contain)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 快捷选项按钮
      Row({ space: 10 }) {
        ForEach(this.getCheckInTask()?.options ?? ['完成', '做了一部分', '没做...'], (opt: string, idx: number) => {
          Button() {
            Text(opt)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(
                this.currentTodayStatus(this.getCheckInGoal().id) === this.optionStatus(idx)
                  ? '#FFFFFF'
                  : (themeTokens(this.theme).isDark ? themeTokens(this.theme).textPrimary : '#2B2620')
              )
          }
            .backgroundColor(
              this.currentTodayStatus(this.getCheckInGoal().id) === this.optionStatus(idx)
                ? '#1D1D1F'
                : (themeTokens(this.theme).isDark ? 'rgba(255,255,255,0.08)' : '#FFFFFF')
            )
            .borderRadius(uiTokens.pillRadius)
            .padding({ left: 18, right: 18, top: 10, bottom: 10 })
            .border({
              width: this.currentTodayStatus(this.getCheckInGoal().id) === this.optionStatus(idx) ? 0 : 0.5,
              color: themeTokens(this.theme).isDark ? 'rgba(255,255,255,0.18)' : 'rgba(0,0,0,0.08)'
            })
            .onClick(() => {
              this.setTodayStatus(this.getCheckInGoal().id, this.optionStatus(idx));
            })
        }, (opt: string, idx: number) => opt + idx)
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 18 })
      .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
      .borderRadius(20)
    .border({ width: 1, color: themeTokens(this.theme).isDark ? 'rgba(255,255,255,0.12)' : '#E1E5EC' })
    .gesture(
      SwipeGesture({ direction: SwipeDirection.Vertical })
        .onAction((event: GestureEvent) => {
          if (Math.abs(event.offsetY) < 40) {
            return; // 忽略小幅度滑动，避免误触
          }
          if (event.offsetY > 0) {
            this.swipeCheckIn(-1); // 下滑：上一个
          } else {
            this.swipeCheckIn(1); // 上滑：下一个
          }
        })
    )
  }

  // 所有计划进度条：横向滑动，每个计划一个胶囊
  @Builder
  progressBar() {
    List({ space: 8 }) {
      ForEach(goalRepository.getGoals().slice(), (g: Goal) => {
        ListItem() {
          Row({ space: 6 }) {
            Circle()
              .width(6)
              .height(6)
              .fill(healthColor(g.health))

            Text(g.title)
              .fontSize(13)
              .fontColor(themeTokens(this.theme).textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })

            Text(g.type === 'short' && g.dueDays !== undefined ? formatDueDays(g.dueDays) : `${g.progress}%`)
              .fontSize(13)
              .fontColor(themeTokens(this.theme).textTertiary)
          }
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
          .borderRadius(uiTokens.pillRadius)
          .border({
            width: 0.5,
            color: themeTokens(this.theme).isDark ? 'rgba(255,255,255,0.12)' : 'rgba(0,0,0,0.06)'
          })
        }
      }, (g: Goal) => g.id)
    }
    .width('100%')
    .height(40)
    .listDirection(Axis.Horizontal)
    .scrollBar(BarState.Off)
  }

  @Builder
  draftCard(m: ChatMessage) {
    Column({ space: 8 }) {
      Text(m.draftTitle ?? '')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(themeTokens(this.theme).textPrimary)
        .alignSelf(ItemAlign.Start)
      ForEach(m.steps ?? [], (s: DraftStep) => {
        Row({ space: 8 }) {
          Text(s.done ? '✓' : '○')
            .fontColor(s.done ? $r('app.color.health_green') : themeTokens(this.theme).textTertiary)
          Text(s.text)
            .fontSize(13)
            .fontColor(themeTokens(this.theme).textSecondary)
            .layoutWeight(1)
        }
        .width('100%')
      }, (s: DraftStep) => s.text)
    }
    .width('100%')
    .padding(14)
    .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
    .borderRadius(uiTokens.cardRadius)
    .margin({ left: 16, right: 16 })
    .alignItems(HorizontalAlign.Start)
  }

  // 预警纠偏三出口（2d）
  @Builder
  branchesCard(m: ChatMessage) {
    Row({ space: 8 }) {
      ForEach(m.branches ?? [], (b: string) => {
        Button(b)
          .height(36)
          .fontSize(13)
          .fontColor($r('app.color.accent_blue'))
          .backgroundColor(themeTokens(this.theme).bubbleAi)
          .borderRadius(18)
          .onClick(() => {
            this.messages.push({ id: 'u' + Date.now().toString(), role: 'user', kind: 'text', text: b });
          })
      }, (b: string) => b)
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column() {
      // 日期时间 + 主题材质 pill
      Row() {
        Text(this.dateTimeStr)
          .fontSize(13)
          .fontColor(themeTokens(this.theme).textSecondary)

        Row({ space: 6 }) {
          Circle()
            .width(8)
            .height(8)
            .fill(themeDot(this.theme))
          Text(themeLabel(this.theme))
            .fontSize(13)
            .fontColor(themeTokens(this.theme).textSecondary)
        }
        .padding({ left: 10, right: 10, top: 5, bottom: 5 })
        .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
        .borderRadius(14)
        .onClick(() => {
          const themes: string[] = ['liquid', 'warm', 'dark', 'paper'];
          const idx: number = themes.indexOf(this.theme);
          this.theme = themes[(idx + 1) % themes.length];
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 18, bottom: 14 })
      .justifyContent(FlexAlign.SpaceBetween)
      .alignItems(VerticalAlign.Center)

      // 顶部状态轮播卡：每个计划状态轮流展示
      // 外层用 padding 16 包裹，与上方日期行机制一致（避免 width('100%')+margin 被钳制导致错位）；内层卡片 width('100%') 铺满
      Row() {
        Row({ space: 10 }) {
          // 轮播状态点：按 UI 图，红色（停滞）用橙琥珀，黄/绿保持原健康色
          Circle()
            .width(8)
            .height(8)
            .fill(capsuleHealthColor(goalRepository.getGoals()[this.statusIndex].health))

          Text(goalStatusText(goalRepository.getGoals()[this.statusIndex]))
            .fontSize(14)
            .fontColor(themeTokens(this.theme).textPrimary)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.MARQUEE })

          Text('›')
            .fontSize(16)
            .fontColor(themeTokens(this.theme).textTertiary)
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        // 暖黄奶油色卡片（非暗黑主题下，比原 #F5F2ED 更黄更深一档），细黄边框；暗黑主题仍用 theme cardBg 且不描黄边
        .backgroundColor(themeTokens(this.theme).isDark ? themeTokens(this.theme).cardBg : '#FAFCE6')
        .border({ width: themeTokens(this.theme).isDark ? 0 : 0.5, color: '#E8D49E' })
        .borderRadius(uiTokens.cardRadius)
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          this.rotateStatus();
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16 })

      // 今日打卡卡片（日检视）：上下滑动切换计划
      Row() {
        this.checkInCard()
      }
      .width('100%')
      .margin({ top: 12 })
      .padding({ left: 16, right: 16 })

      // 所有计划进度条：横向滑动查看全部计划
      Row() {
        this.progressBar()
      }
      .width('100%')
      .margin({ top: 12 })
      .padding({ left: 16, right: 16 })

      Scroll() {
        Column({ space: 12 }) {
          ForEach(this.messages, (m: ChatMessage) => {
            if (m.role === 'user') {
              Row() {
                Blank()
                Text(m.text ?? '')
                  .fontSize(15)
                  .fontColor('#FFFFFF')
                  .padding(12)
                  .backgroundColor($r('app.color.accent_blue'))
                  .borderRadius(12)
                  .constraintSize({ maxWidth: '78%' })
              }
              .width('100%')
            } else if (m.kind === 'text') {
              Row() {
                Text(m.text ?? '')
                  .fontSize(15)
                  .fontColor(themeTokens(this.theme).textPrimary)
                  .padding(12)
                  .backgroundColor(themeTokens(this.theme).bubbleAi)
                  .borderRadius(12)
                  .constraintSize({ maxWidth: '78%' })
                Blank()
              }
              .width('100%')
            } else if (m.kind === 'draft') {
              this.draftCard(m)
            } else {
              this.branchesCard(m)
            }
          }, (m: ChatMessage) => m.id)
        }
        .padding({ left: 16, right: 16, top: 16, bottom: 8 })
      }
      .layoutWeight(1)
      .width('100%')

      // 底部输入区：参照 v2 截图——低矮半透明胶囊条 + 细边框
      Row({ space: 8 }) {
        TextInput({ placeholder: '说点什么，或丢个新想法进来…', text: this.input })
          .onChange((v: string) => {
            this.input = v;
          })
          .layoutWeight(1)
          .height(32)
          .backgroundColor('rgba(255,255,255,0)')
          .borderRadius(uiTokens.pillRadius)
          .padding({ left: 8, right: 8 })
          .fontColor(themeTokens(this.theme).textPrimary)
          .fontSize(14)
          .placeholderColor(themeTokens(this.theme).inputPh)
        Button() {
          Text('↑')
            .fontSize(15)
            .fontColor(themeTokens(this.theme).sendText)
        }
          .width(32)
          .height(32)
          .borderRadius(uiTokens.pillRadius)
          .linearGradient({
            angle: 180,
            colors: themeTokens(this.theme).sendGrad
          })
          .onClick(() => {
            const text: string = this.input.trim();
            if (text) {
              this.messages.push({ id: 'u' + Date.now().toString(), role: 'user', kind: 'text', text: text });
              this.input = '';
              this.messages.push({
                id: 'a' + Date.now().toString(),
                role: 'ai',
                kind: 'text',
                text: '收到，我先记下了。需要我现在帮你拆解，还是先放候航区？'
              });
            }
          })
      }
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })
      .margin({ left: 16, right: 16, bottom: this.inputBottom })
      // 清透玻璃：去掉 Mate X5 上发白的 backgroundBlurStyle 蒙版，改用半透渐变模拟顶部折射光影
      .linearGradient({ angle: 180, colors: themeTokens(this.theme).inputAreaGrad })
      .borderRadius(uiTokens.pillRadius)
      .border({ width: 1, color: themeTokens(this.theme).inputBorder })
    }
    .width('100%')
    .height('100%')
    .radialGradient({
      center: ['38%', '26%'],
      radius: '90%',
      colors: themeTokens(this.theme).bgColors
    })
    .backgroundImage(this.theme === 'liquid' ? $r('app.media.glass_bg') : $r('app.media.transparent'))
    .backgroundImageSize(ImageSize.Cover)
  }
}
