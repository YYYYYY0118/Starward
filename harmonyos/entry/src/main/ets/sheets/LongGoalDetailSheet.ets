// 长期目标详情 Sheet（底部上拉弹窗）。由 BoardPage 配合 BottomSheet 使用，
// 自身负责 70% 高度、顶部圆角与上滑过渡；关闭通过 @Link show 反写。
import { goalRepository, RepoSnapshot, EMPTY_REPO_SNAPSHOT } from '../data/GoalRepository';
import { Goal, KRItem, KRMilestone } from '../models';
import { themeTokens, uiTokens } from '../theme';
import { milestoneColor, milestoneLabel, deriveMilestoneStatus, ACCENT_WARN, SUCCESS_GREEN, SUCCESS_BG, krProgress, computePlanProgress } from '../utils/goalLogic';

@Component
export struct LongGoalDetailSheet {
  goal: Goal = {} as Goal;
  @Link show: boolean;
  @StorageLink('repoSnapshot') @Watch('syncLiveGoal') repoSnapshot: RepoSnapshot = EMPTY_REPO_SNAPSHOT;
  @State liveGoal: Goal = {} as Goal;
  @StorageLink('theme')
  theme: string = 'liquid';

  @State editingKey: string = '';        // 详情页正在拖动设进度的 m（'km_<krIdx>_<mIdx>'）
  @State dragProgress: number = 0;       // 拖动中的临时进度 0-100
  @State dragging: boolean = false;      // 是否处于水平拖动中（解耦"松手退出放大态"与"松手保存"，避免时序竞争漏存）
  @State expandedKrKeys: string[] = [];  // KR 折叠态：记录已展开的 KR key('kr_<idx>')，默认全折叠只展示 KR
  private panLastX: number = 0;           // 拖动差分基准 x（非 @State，仅手势回调内用）

  aboutToAppear(): void {
    // 兜底：先用父传真实 goal 初始化，避免 repoSnapshot 未就绪时 liveGoal 为空对象导致 build 崩
    this.liveGoal = this.goal;
    this.syncLiveGoal();
  }

  // 数据源切到全局 repoSnapshot：详情页打开后 repository 变化（如拖动设 m 进度会重建快照），
  // 这里按 goal.id 取出最新 goal 同步到 liveGoal，使圆点 status / KR 进度条 / 总进度一起刷新
  syncLiveGoal(): void {
    const found: Goal | undefined = this.repoSnapshot.goals.find((g: Goal): boolean => String(g.id) === String(this.goal.id));
    if (found) {
      // 关键：必须赋「新引用」的 goal。仓库 setMilestoneProgress 改的是同一批对象引用，
      // publishSnapshot 虽生成新 RepoSnapshot 实例，但 goals 里仍是同一 goal 引用，
      // 若直接 this.liveGoal = found（同引用），@State 判定无变化 → build 不重渲 →
      // 圆点 status / KR 进度 / 总进度全卡旧值。深拷贝生成新对象，嵌套 progress/status 取最新值。
      this.liveGoal = JSON.parse(JSON.stringify(found)) as Goal;
    }
  }

  // 跨所有 KR 找进行中的关键步骤标题（副标题用）
  getActiveMilestoneTitle(): string {
    const krs: KRItem[] = this.liveGoal.krs ?? [];
    for (const kr of krs) {
      const ms: KRMilestone[] = kr.milestones ?? [];
      const active: KRMilestone | undefined = ms.find((m: KRMilestone): boolean => deriveMilestoneStatus(m) === 'active');
      if (active) {
        return active.title;
      }
    }
    return '';
  }

  // 目标总进度：与 BoardPage 卡片同口径（短期=行动完成率 / 长期=各 KR 进度均值）
  overallProgress(): number {
    return computePlanProgress(this.liveGoal);
  }

  hasKrs(): boolean {
    return this.liveGoal.krs !== undefined && this.liveGoal.krs.length > 0;
  }

  // KR 折叠：默认折叠，只展示 KR 标题/进度；点击头部切换展开/收起 m 列表
  krKey(idx: number): string {
    return 'kr_' + idx.toString();
  }

  isKrExpanded(idx: number): boolean {
    return this.expandedKrKeys.indexOf(this.krKey(idx)) >= 0;
  }

  toggleKr(idx: number): void {
    const key: string = this.krKey(idx);
    const pos: number = this.expandedKrKeys.indexOf(key);
    if (pos >= 0) {
      // 收起：从数组移除（生成新引用，确保 @State 数组触发 ForEach/@Watch 重渲）
      this.expandedKrKeys = this.expandedKrKeys.filter((k: string): boolean => k !== key);
    } else {
      this.expandedKrKeys = [...this.expandedKrKeys, key];
    }
  }

  // 详情页 m 项：长按放大 + 左右拖动设进度
  mKey(krIdx: number, mIdx: number): string {
    return 'km_' + krIdx.toString() + '_' + mIdx.toString();
  }

  isMEditing(krIdx: number, mIdx: number): boolean {
    return this.editingKey === this.mKey(krIdx, mIdx);
  }

  mDisplayProgress(m: KRMilestone, krIdx: number, mIdx: number): number {
    return this.isMEditing(krIdx, mIdx) ? this.dragProgress : (m.progress ?? 0);
  }

  // 拖动收尾：松手(onActionEnd)或被中断(onActionCancel)都走这里，确保进度必落库（避免"松手变回0"）。
  // 仅在本次手势会话确实开始过拖动(dragging=true)时才写；写完后复位状态。
  commitDrag(krIdx: number, mIdx: number): void {
    if (!this.dragging) {
      return;
    }
    this.dragging = false;
    const p: number = Math.round(this.dragProgress);
    goalRepository.setMilestoneProgress(this.liveGoal.id, krIdx, mIdx, p);
    this.editingKey = '';
  }

  build() {
    Column({ space: 0 }) {
      // 顶部短横条（点击关闭，与蒙层点击关闭一致）
      Row() {
        Row()
          .width(40)
          .height(4)
          .backgroundColor(themeTokens(this.theme).textTertiary)
          .borderRadius(uiTokens.pillRadius)
      }
      .width('100%')
      .padding({ top: 12, bottom: 12 })
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.show = false;
      })

      Scroll() {
        Column({ space: 20 }) {
          // 类型标签
          Text('长期目标')
            .fontSize(12)
            .fontColor(ACCENT_WARN)
            .alignSelf(ItemAlign.Start)

          // 标题
          Text(this.liveGoal.title)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(themeTokens(this.theme).textPrimary)
            .alignSelf(ItemAlign.Start)

          // 总进度（与 BoardPage 卡片同口径：短期=行动完成率 / 长期=各 KR 进度均值）
          Column({ space: 6 }) {
            Row() {
              Text('总进度')
                .fontSize(12)
                .fontColor(themeTokens(this.theme).textTertiary)
              Text(`${this.overallProgress()}%`)
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor(uiTokens.accentGold)
                .layoutWeight(1)
                .textAlign(TextAlign.End)
            }
            .width('100%')
            // 进度条
            Row() {
              Row()
                .width(`${this.overallProgress()}%`)
                .height('100%')
                .backgroundColor(uiTokens.accentGold)
                .borderRadius(uiTokens.pillRadius)
            }
            .width('100%')
            .height(6)
            .backgroundColor(themeTokens(this.theme).bubbleAi)
            .borderRadius(uiTokens.pillRadius)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          // 北极星指标
          if (this.liveGoal.polaris) {
            Column({ space: 6 }) {
              Text('北极星指标')
                .fontSize(12)
                .fontColor(themeTokens(this.theme).textTertiary)
                .alignSelf(ItemAlign.Start)
              Text(this.liveGoal.polaris)
                .fontSize(16)
                .fontColor(themeTokens(this.theme).textPrimary)
                .alignSelf(ItemAlign.Start)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }

          // KR 树（KR 量化进度 + 关键步骤）
          if (this.hasKrs()) {
            Column({ space: uiTokens.listSpace }) {
              Text('关键结果')
                .fontSize(12)
                .fontColor(themeTokens(this.theme).textTertiary)
                .alignSelf(ItemAlign.Start)
              ForEach(this.liveGoal.krs ?? [], (kr: KRItem, idx: number) => {
                Column({ space: 6 }) {
                  Row({ space: 8 }) {
                    Text(kr.title)
                      .fontSize(15)
                      .fontColor(themeTokens(this.theme).textPrimary)
                      .layoutWeight(1)
                    if (kr.kr || (kr.milestones && kr.milestones.length > 0)) {
                      Text(`${krProgress(kr)}%`)
                        .fontSize(13)
                        .fontWeight(FontWeight.Bold)
                        .fontColor(uiTokens.accentGold)
                    }
                    // 有 m 才显示展开箭头（无 m 的 KR 无需折叠）
                    if (kr.milestones && kr.milestones.length > 0) {
                      SymbolGlyph($r('sys.symbol.chevron_down'))
                        .fontSize(16)
                        .fontColor([themeTokens(this.theme).textTertiary])
                        .rotate({ angle: this.isKrExpanded(idx) ? 0 : -90 })
                        .animation({ duration: 200, curve: Curve.EaseInOut })
                    }
                  }
                  .width('100%')
                  .onClick(() => {
                    if (kr.milestones && kr.milestones.length > 0) {
                      this.toggleKr(idx);
                    }
                  })
                  if (kr.kr) {
                    Row() {
                      Row()
                        .width(`${krProgress(kr)}%`)
                        .height('100%')
                        .backgroundColor(uiTokens.accentGold)
                        .borderRadius(2)
                        .margin({ top: 2 })
                    }
                    .width('100%')
                    .height(4)
                    .backgroundColor(themeTokens(this.theme).bubbleAi)
                    .borderRadius(2)
                  }
                  // 默认折叠 m：仅 KR 已展开时渲染关键步骤列表（点击 KR 头部切换）
                  if (this.isKrExpanded(idx) && kr.milestones && kr.milestones.length > 0) {
                    Column({ space: 6 }) {
                      ForEach(kr.milestones, (m: KRMilestone, i: number) => {
                      Stack({ alignContent: Alignment.Start }) {
                        // 进度填充：左侧深色、右侧留浅底，按完成度从左侧延展（不整体变色）
                        Row() {}
                          .width(`${Math.round(this.mDisplayProgress(m, idx, i))}%`)
                          .height('100%')
                          .backgroundColor('rgba(212,175,90,0.5)')
                          .borderRadius(uiTokens.pillRadius)
                        // 内容层（透明背景，浮于填充之上）
                        Row({ space: 8 }) {
                          Circle()
                            .width(8)
                            .height(8)
                            .fill(milestoneColor(deriveMilestoneStatus(m)))
                          Text(m.title)
                            .fontSize(13)
                            .fontColor(themeTokens(this.theme).textPrimary)
                            .layoutWeight(1)
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                          Text(`${Math.round(this.mDisplayProgress(m, idx, i))}%`)
                            .fontSize(12)
                            .fontColor(themeTokens(this.theme).textSecondary)
                            .textAlign(TextAlign.End)
                        }
                        .width('100%')
                        .height('100%')
                        .padding({ left: 14, right: 14 })
                      }
                      .width('100%')
                      .height(44)
                      .borderRadius(uiTokens.pillRadius)
                      .backgroundColor('rgba(212,175,90,0.12)')
                      .scale({ x: this.isMEditing(idx, i) ? 1.06 : 1.0, y: this.isMEditing(idx, i) ? 1.06 : 1.0 })
                      .animation({ duration: 160, curve: Curve.EaseOut })
                      // 长按放大 + 水平拖动设进度：统一由 PanGesture 处理（按下即进入放大编辑态，拖动设进度，松手保存）。
                      // ⚠️ 不要用 LongPress + Pan 组合：同一根手指上 LongPress 识别成功后，Pan 收不到后续 move 事件，
                      //    onActionUpdate 不触发 → dragProgress 卡在初始值 → 松手存回原值（"松手变0"假象，四轮未决根因）。
                      //    Pan 的 distance:5 保证纯点击（无 5px 移动）不触发，等价于"按住胶囊才放大/拖动"，与长按诉求一致。
                      .priorityGesture(
                        PanGesture({ direction: PanDirection.Horizontal, distance: 5 })
                          .onActionStart((e: GestureEvent) => {
                            this.dragging = true;
                            if (this.editingKey !== this.mKey(idx, i)) {
                              this.editingKey = this.mKey(idx, i);
                              this.dragProgress = this.liveGoal.krs?.[idx]?.milestones?.[i]?.progress ?? 0;
                            }
                            this.panLastX = e.offsetX;
                          })
                          .onActionUpdate((e: GestureEvent) => {
                            if (!this.dragging) {
                              return;
                            }
                            this.dragProgress = Math.max(0, Math.min(100, this.dragProgress + (e.offsetX - this.panLastX) / 2));
                            this.panLastX = e.offsetX;
                          })
                          .onActionEnd(() => {
                            this.commitDrag(idx, i);
                          })
                          .onActionCancel(() => {
                            this.commitDrag(idx, i);
                          })
                      )
                    }, (m: KRMilestone, i: number) => 'km_' + idx.toString() + '_' + i.toString() + '_' + (m.progress ?? 0).toString())
                    }
                    .width('100%')
                    .transition(TransitionEffect.OPACITY.combine(
                      TransitionEffect.translate({ y: 8 })
                    ).animation({ duration: 220, curve: Curve.EaseOut }))
                  }
                .width('100%')
                .padding(10)
                .backgroundColor(themeTokens(this.theme).bubbleAi)
                .borderRadius(12)
              }, (kr: KRItem, idx: number) => 'kr_' + idx.toString() + '_' + krProgress(kr).toString())
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }

          // AI 评估
          if (this.liveGoal.aiAssessment) {
            Column({ space: 6 }) {
              Text('AI 可行性评估')
                .fontSize(12)
                .fontColor(SUCCESS_GREEN)
                .alignSelf(ItemAlign.Start)
              Text(this.liveGoal.aiAssessment)
                .fontSize(14)
                .fontColor(SUCCESS_GREEN)
                .alignSelf(ItemAlign.Start)
            }
            .width('100%')
            .padding(12)
            .backgroundColor(SUCCESS_BG)
            .borderRadius(12)
            .alignItems(HorizontalAlign.Start)
          }

          // 起止时间
          Text(`开始 ${this.liveGoal.startDate ?? '-'} · 目标 ${this.liveGoal.endDate ?? '-'}`)
            .fontSize(12)
            .fontColor(themeTokens(this.theme).textTertiary)
            .alignSelf(ItemAlign.Start)

          // 底部留白
          Row().height(20)
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 8, bottom: 24 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .align(Alignment.TopStart)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(themeTokens(this.theme).sheetBg)
    .borderRadius({ topLeft: uiTokens.sheetRadius, topRight: uiTokens.sheetRadius })
    .transition(TransitionEffect.translate({ y: '100%' }).animation({ duration: 320, curve: Curve.EaseOut }))
  }
}
