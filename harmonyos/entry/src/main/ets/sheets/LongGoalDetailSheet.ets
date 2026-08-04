// 长期目标详情 Sheet（底部上拉弹窗）。由 BoardPage 配合 BottomSheet 使用，
// 自身负责 70% 高度、顶部圆角与上滑过渡；关闭通过 @Link show 反写。
import { goalRepository, RepoSnapshot, EMPTY_REPO_SNAPSHOT } from '../data/GoalRepository';
import { Goal, KRItem, KRMilestone } from '../models';
import { themeTokens, uiTokens } from '../theme';
import { milestoneColor, milestoneLabel, deriveMilestoneStatus, ACCENT_WARN, SUCCESS_GREEN, SUCCESS_BG, krProgress, computePlanProgress } from '../utils/goalLogic';

// m 胶囊星星点缀的结构（ArkTS 严格模式要求显式 interface，禁止内联对象类型）。
interface StarMark {
  order: number;   // 全局序号 0..N-1，用于里程碑点亮阈值
  gap: number;     // 横向分布权重（layoutWeight，避开 Dimension 百分比字符串）
  row: number;     // 0=顶边 1=底边，上下随机分布
  size: number;
  opacity: number;
}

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
  // 防闪核心：本页自己拥有的进度显示值，按 mKey 存。拖动中写 dragProgress、提交后 persist 进 editProgress[key]。
  // 显示值永不切数据源（不区分 editing/非 editing 读 liveGoal.m.progress），故 editingKey 的翻转与 @Watch 换 liveGoal
  // 引用不再影响"显示值"，从根上消除松手竞态闪烁。
  @State editProgress: Record<string, number> = {};
  @State dragging: boolean = false;      // 是否处于水平拖动中（解耦"松手退出放大态"与"松手保存"，避免时序竞争漏存）
  @State expandedKrKeys: string[] = [];  // KR 折叠态：记录已展开的 KR key('kr_<idx>')，默认全折叠只展示 KR
  private panLastX: number = 0;           // 拖动差分基准 x（非 @State，仅手势回调内用）

  aboutToAppear(): void {
    // 兜底：先用父传真实 goal 初始化，避免 repoSnapshot 未就绪时 liveGoal 为空对象导致 build 崩
    this.liveGoal = this.goal;
    // 打开详情页时清空本页进度缓存：首次显示从仓库 liveGoal.m.progress 读；
    // 注意不能放在 @Watch('syncLiveGoal') 里清，否则 health refresh 滞后返回旧快照会把已提交的进度回退掉。
    this.editProgress = {};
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
    // ⚠️ 故意不清空 editProgress！editProgress 持久持有本页已提交的本地进度值，
    // 用于顶住「服务端 health refresh 滞后返回旧快照」造成的回退（拖动后约 1s 回到拖动前）。
    // setMilestoneProgress 同步改本地 m.progress + 异步 POST 后端；若后端已更新，health refresh
    // 返回的 liveGoal.m.progress 也=p，editProgress 留着读到的仍是 p，无副作用；
    // 若后端滞后返回旧值，editProgress 顶住本地新值 → 不回退。需全量重置时（如重新打开详情页）
    // 由调用方显式 this.editProgress = {} 即可，不在 @Watch 里自动清。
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
    const expand: boolean = pos < 0;
    // animateTo 包裹状态变更：让 KR 灰色卡片高度平滑展开/收缩，与 m 列表淡入同时间轴（消除"背景瞬缩、胶囊慢半拍"的割裂感）
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
      if (expand) {
        this.expandedKrKeys = [...this.expandedKrKeys, key];
      } else {
        // 收起：从数组移除（生成新引用，确保 @State 数组触发 ForEach/@Watch 重渲）
        this.expandedKrKeys = this.expandedKrKeys.filter((k: string): boolean => k !== key);
      }
    });
  }

  // 详情页 m 项：长按放大 + 左右拖动设进度
  mKey(krIdx: number, mIdx: number): string {
    return 'km_' + krIdx.toString() + '_' + mIdx.toString();
  }

  isMEditing(krIdx: number, mIdx: number): boolean {
    return this.editingKey === this.mKey(krIdx, mIdx);
  }

  mDisplayProgress(m: KRMilestone, krIdx: number, mIdx: number): number {
    const key: string = this.mKey(krIdx, mIdx);
    if (this.isMEditing(krIdx, mIdx)) {
      return this.dragProgress;
    }
    // 显示值优先本页 editProgress（拖动提交后 persist 到这里），否则回退仓库 m.progress。
    // 关键：editing 态与非 editing 态都从"已确定值"读取，不随 editingKey 翻转切数据源 → 无竞态闪烁。
    const v: number | undefined = this.editProgress[key];
    return v !== undefined ? v : (m.progress ?? 0);
  }

  // m 胶囊填充渐变：左端固定浅蓝，右端在「浅蓝→深靛蓝」间按进度插值。
  // 完成度低(如10%)→右端仍接近浅蓝，整条偏浅；完成度高(如90%)→右端才到很深靛蓝。
  mProgressGradient(p: number): LinearGradient {
    const t: number = Math.max(0, Math.min(100, p)) / 100;
    const r: number = Math.round(125 + (38 - 125) * t);
    const g: number = Math.round(150 + (60 - 150) * t);
    const b: number = Math.round(255 + (185 - 255) * t);
    const leftAlpha: number = 0.4 + 0.1 * t;
    const rightAlpha: number = 0.55 + 0.45 * t;
    return {
      angle: 90,
      colors: [
        [`rgba(125,150,255,${leftAlpha.toFixed(2)})`, 0.0],
        [`rgba(${r},${g},${b},${rightAlpha.toFixed(2)})`, 1.0]
      ]
    } as LinearGradient;
  }

  // 在胶囊上固定的"里程碑"星星：位置随机(确定性伪随机)、不随进度平移；
  // 大小/亮度/上下行随机；显示逻辑由阈值(每颗星对应 order/N 进度)在渲染层按 mDisplayProgress 决定亮/灭。
  mStars(krIdx: number, mIdx: number): StarMark[] {
    const stars: StarMark[] = [];
    const n: number = 5; // 稍多一点，上下错落更自然
    for (let k: number = 0; k < n; k++) {
      const v1: number = Math.sin(krIdx * 12.9898 + mIdx * 78.233 + k * 37.719) * 43758.5453;
      const f1: number = v1 - Math.floor(v1); // 0~1 横向位置
      const v2: number = Math.sin(krIdx * 39.346 + mIdx * 11.135 + k * 83.155) * 24634.6345;
      const f2: number = v2 - Math.floor(v2); // 0~1 大小/亮度
      const v3: number = Math.sin(krIdx * 7.137 + mIdx * 53.719 + k * 19.421) * 31567.1234;
      const f3: number = v3 - Math.floor(v3); // 0~1 上下行
      const star: StarMark = {
        order: k,
        gap: 1 + Math.round(f1 * 10),          // 1~11 横向权重
        row: f3 < 0.5 ? 0 : 1,                  // 顶/底随机
        size: 8 + Math.round(f2 * 6),          // 8~14 字号
        opacity: 0.5 + f2 * 0.45               // 0.5~0.95 白色
      };
      stars.push(star);
    }
    return stars;
  }

  // 按 row 取顶边星星
  mStarsTop(krIdx: number, mIdx: number): StarMark[] {
    return this.mStars(krIdx, mIdx).filter((s: StarMark): boolean => s.row === 0);
  }

  // 按 row 取底边星星
  mStarsBottom(krIdx: number, mIdx: number): StarMark[] {
    return this.mStars(krIdx, mIdx).filter((s: StarMark): boolean => s.row === 1);
  }

  // 拖动收尾：松手(onActionEnd)或被中断(onActionCancel)都走这里，确保进度必落库（避免"松手变回0"）。
  // 仅在本次手势会话确实开始过拖动(dragging=true)时才写；写完后复位状态。
  commitDrag(krIdx: number, mIdx: number): void {
    if (!this.dragging) {
      return;
    }
    this.dragging = false;
    const p: number = Math.round(this.dragProgress);
    const key: string = this.mKey(krIdx, mIdx);
    goalRepository.setMilestoneProgress(this.liveGoal.id, krIdx, mIdx, p);
    // 架构级防闪(第九版)：显示值改由本页 @State editProgress[key] 提供，永不切数据源——
    // 拖动中写它、提交后也写它(p)，editingKey 只管 scale 放大，与"显示值"解耦。
    // 松手清不清 editingKey 都不影响显示值，彻底斩断"清 editingKey ↔ @Watch 换 liveGoal 引用"的竞态。
    // 删掉旧版 liveGoal=next 深拷贝双写：@Watch('syncLiveGoal') 自会更新 liveGoal 为仓库新值，
    // 这里再赋一次副本会造成"双赋值/双重渲"，反而可能引入重渲抖动，故交给 @Watch 单一来源。
    this.editProgress[key] = p;
    // scale 平滑退出：animateTo 仅包裹 editingKey，不涉进度显示值（已解耦），二者不再竞争。
    animateTo({ duration: 160, curve: Curve.EaseOut }, () => {
      this.editingKey = '';
    });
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
            // 进度条（星空极光蓝紫）
            Row() {
              Row()
                .width(`${this.overallProgress()}%`)
                .height('100%')
                .backgroundColor('#6E8BFF')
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
                        .backgroundColor('#6E8BFF')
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
                        // 进度填充：左浅右深星空渐变带，右端深浅随进度(10%浅→90%深)插值。
                        // ⚠️ 显式 .animation({duration:0}) 覆盖父级 Stack 的 160ms 全局动画：
                        // 进度条宽度必须立即跟手/立即到位，不能被缩放动画劫持（否则拖动/松手时宽度的 160ms 缓动叠加缩放退出 → 视觉抖一下/闪）。
                        Row() {}
                          .width(`${Math.round(this.mDisplayProgress(m, idx, i))}%`)
                          .height('100%')
                          .linearGradient(this.mProgressGradient(this.mDisplayProgress(m, idx, i)))
                          .borderRadius(uiTokens.pillRadius)
                          .animation({ duration: 0 })
                        // 里程碑星星：位置随机固定(上下两行)、不随进度平移；
                        // 向右拖过某颗星阈值(order/N)逐颗点亮，向左退回逐颗消失。
                        Column({ space: 0 }) {
                          // 顶边星星
                          Row() {
                            ForEach(this.mStarsTop(idx, i), (s: StarMark, k: number) => {
                              Blank().layoutWeight(s.gap)
                              Text('✦')
                                .fontSize(s.size)
                                .fontColor('#FFFFFF')
                                .opacity(this.mDisplayProgress(m, idx, i) >= (s.order + 1) / this.mStars(idx, i).length * 100 ? s.opacity : 0)
                                // 二分实证(第七版)：临时去掉 .transition 与 .animation，改纯即时 opacity，
                                // 验证"整个胶囊闪/进度变才闪"是否由 star 的 transition+animation 双机制叠加引发。
                                .animation({ duration: 0 })
                            }, (s: StarMark, k: number) => 'star_top_' + k.toString())
                            Blank().layoutWeight(1)
                          }
                          .layoutWeight(1)
                          .width('100%')
                          // 底边星星
                          Row() {
                            ForEach(this.mStarsBottom(idx, i), (s: StarMark, k: number) => {
                              Blank().layoutWeight(s.gap)
                              Text('✦')
                                .fontSize(s.size)
                                .fontColor('#FFFFFF')
                                .opacity(this.mDisplayProgress(m, idx, i) >= (s.order + 1) / this.mStars(idx, i).length * 100 ? s.opacity : 0)
                                // 二分实证(第七版)：临时去掉 .transition，改纯即时 opacity，验证 star 双机制是否为凶手
                                .animation({ duration: 0 })
                            }, (s: StarMark, k: number) => 'star_bottom_' + k.toString())
                            Blank().layoutWeight(1)
                          }
                          .layoutWeight(1)
                          .width('100%')
                        }
                        .width('100%')
                        .height('100%')
                        .justifyContent(FlexAlign.SpaceBetween)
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
                        // 内容层同样覆盖父级 160ms 动画，文本/圆点立即刷新，不跟随缩放缓动
                        .animation({ duration: 0 })
                        .width('100%')
                        .height('100%')
                        .padding({ left: 14, right: 14 })
                      }
                      .width('100%')
                      .height(44)
                      .borderRadius(uiTokens.pillRadius)
                      .backgroundColor('rgba(110,139,255,0.12)')
                      // ⚠️ 关键：scale 不用 .animation（全局属性动画会劫持子树 width/文本，松手时缩放退出与进度立即到位错位→闪）。
                      // scale 的进入/退出改由 onActionStart/commitDrag 里的 animateTo 单独包裹，只作用于 scale，不波及进度条宽度。
                      .scale({ x: this.isMEditing(idx, i) ? 1.06 : 1.0, y: this.isMEditing(idx, i) ? 1.06 : 1.0 })
                      // 长按放大 + 水平拖动设进度：统一由 PanGesture 处理（按下即进入放大编辑态，拖动设进度，松手保存）。
                      // ⚠️ 不要用 LongPress + Pan 组合：同一根手指上 LongPress 识别成功后，Pan 收不到后续 move 事件，
                      //    onActionUpdate 不触发 → dragProgress 卡在初始值 → 松手存回原值（"松手变0"假象，四轮未决根因）。
                      //    Pan 的 distance:5 保证纯点击（无 5px 移动）不触发，等价于"按住胶囊才放大/拖动"，与长按诉求一致。
                      .priorityGesture(
                        PanGesture({ direction: PanDirection.Horizontal, distance: 5 })
                          .onActionStart((e: GestureEvent) => {
                            this.dragging = true;
                            if (this.editingKey !== this.mKey(idx, i)) {
                              this.dragProgress = this.liveGoal.krs?.[idx]?.milestones?.[i]?.progress ?? 0;
                              // scale 进入放大：animateTo 单独包裹 editingKey，只动 scale，不波及进度条宽度（width 立即跟手）
                              animateTo({ duration: 160, curve: Curve.EaseOut }, () => {
                                this.editingKey = this.mKey(idx, i);
                              });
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
                    }, (m: KRMilestone, i: number) => 'km_' + idx.toString() + '_' + i.toString())
                    }
                    .width('100%')
                    .transition(TransitionEffect.opacity(0).animation({ duration: 200, curve: Curve.EaseOut }))
                  }
                }
                .width('100%')
                .padding(10)
                .backgroundColor(themeTokens(this.theme).bubbleAi)
                .borderRadius(12)
              }, (kr: KRItem, idx: number) => 'kr_' + idx.toString())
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
