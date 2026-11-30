# Charkle Android 设计系统说明（已迁移至 Windows 11 Fluent 2）

> [!IMPORTANT]
> 本规范已被 Android 端全新的 **Windows 11 Fluent 2 设计系统规范**正式替代。  
> 请直接阅读现行权威规范：[**`fluent2-design-system.md`**](./fluent2-design-system.md)。

## 变更摘要

- **设计语言统一**：Android 端已全面切换至与 Windows 端一致的 **Windows 11 Fluent 2** 视觉与交互语言（纯中性画布、`4dp/8dp/10dp` 锐利建筑圆角、1dp 微斜面边框、WinUI 3 开关与分段控件、平板 3 栏工作台 + 底部状态栏、手机停靠底栏 + 顶部内联搜索栏）。
- **已彻底移除的旧版组件与依赖**：
  - `com.materialkolor:material-kolor-material3`
  - `MaterialExpressiveTheme`、`MotionScheme.expressive()`、`MaterialShapes`（饼干/多边形造型）、`LinearWavyProgressIndicator`、`LoadingIndicator`
  - `CharkleExpressiveTheme.kt`、`ArtworkDynamicTheme.kt`、`ExpressiveComponents.kt`
- **现行实现入口**：
  - [`CharkleFluentTheme.kt`](../../../android/app/src/main/java/com/charkle/android/designsystem/CharkleFluentTheme.kt)
  - [`FluentComponents.kt`](../../../android/app/src/main/java/com/charkle/android/designsystem/FluentComponents.kt)
  - [`AdaptiveRootShell.kt`](../../../android/app/src/main/java/com/charkle/android/ui/shell/AdaptiveRootShell.kt)
