using AwA.Arc;
using AwA.Arc.Mobile;
using AwA.Arc.Special;
using AwAUI.UI;
using MobileButton = AwA.Arc.Mobile.Button;
using MobileButtonVariant = AwA.Arc.Mobile.ButtonVariant;
using MobileSwitch = AwA.Arc.Mobile.Switch;

namespace ArcPocket;

public sealed partial class PocketView
{
  private Node BuildMotion()
  {
    Div counter = new()
    {
      Id = "counter-value", Class = "counter-stage",
      Children = [new AnimatedCounter { Value = _count, Class = "motion-counter", UseRollingDigits = true }]
    };
    counter.Attributes["data-value"] = Number(_count);
    return new Div
    {
      Id = "page-motion", Class = "page-stack",
      Children =
      [
        Label("动画", "page-title"),
        Section("数字滚动", "AnimatedCounter",
          counter,
          Row(
            ActionButton("count-minus", "− 1", () => { _count--; Invalidate(); }, MobileButtonVariant.Tinted),
            ActionButton("count-plus", "+ 1", () => { _count++; Invalidate(); }),
            ActionButton("count-reset", "重置", () => { _count = 128; Invalidate(); }, MobileButtonVariant.Plain))),
        Section("全息卡片", "HoloCard",
          new Div
          {
            Class = "holo-stage",
            Children =
            [
              new HoloCard
              {
                Width = 248, Class = "pocket-holo", Label = "点击翻转 Arc Pocket 卡片",
                IsFlipped = _flipped,
                OnFlippedChanged = value => { _flipped = value; Invalidate(); },
                Front = new Div
                {
                  Class = "holo-face holo-front",
                  Children =
                  [
                    Label("ARC / POCKET", "mono tiny"),
                    new AwAUI.UI.Svg(ArcIcons.Sparkles) { Class = "holo-symbol" },
                    Stack(Label("Arc Pocket", "holo-title"), Label("点击翻转", "tiny"))
                  ]
                },
                Back = new Div
                {
                  Class = "holo-face holo-back",
                  Children = [Label("BACK", "mono tiny"), Label("AwAUI", "holo-back-title"), Label("AwA.Arc.Special", "tiny")]
                }
              }
            ]
          },
          ActionButton("flip-card", _flipped ? "回到正面" : "翻到背面", () => { _flipped = !_flipped; Invalidate(); }, MobileButtonVariant.Tinted)),
        Section("声音可视化", "VoiceOrb",
          new Div
          {
            Class = "orb-stage",
            Children =
            [
              new VoiceOrb
              {
                Size = 156, State = _orbPlaying ? VoiceOrbState.Speaking : VoiceOrbState.Idle,
                AutoPlay = false, ShowControls = false, ShowTranscript = false,
                OutputLevel = _orbPlaying ? 0.55 : 0,
                MotionLevelOverride = _reduceMotion ? ArcMotionLevel.Reduced : _orbPlaying ? ArcMotionLevel.Full : ArcMotionLevel.Off
              }
            ]
          },
          ActionButton("orb-toggle", _orbPlaying ? "暂停动效" : "播放动效", () => { _orbPlaying = !_orbPlaying; Invalidate(); }, MobileButtonVariant.Tinted),
          Label("模拟音量，不使用麦克风", "muted tiny")),
        Label("减少动态效果可在「主题」中设置", "footer-note")
      ]
    };
  }

  private Node BuildTheme() => new Div
  {
    Id = "page-theme", Class = "page-stack",
    Children =
    [
      Label("外观", "page-title"),
      Section("外观", "ArcTheme",
        new MobileSwitch
        {
          Id = "dark-toggle", Label = "深色外观", Checked = _dark,
          CheckedChanged = value => { _dark = value; ApplyTheme(); }
        },
        Label("强调色", "field-caption"),
        new Div
        {
          Class = "swatches",
          Children = [AccentOption("violet", "紫罗兰", "#8658ed"), AccentOption("blue", "海蓝", "#3489ef"), AccentOption("green", "薄荷", "#19a78c"), AccentOption("rose", "玫瑰", "#e85d87")]
        }),
      Section("预览", "Button · Badge · ProgressRing",
        Row(Tag("正在使用", BadgeVariant.Secondary), Tag(_dark ? "Dark" : "Light", BadgeVariant.Outline)),
        Row(new ProgressRing { Value = 72, Size = 78, ShowValue = true, Label = "主题预览" },
          Stack(new MobileButton { Label = "主要操作" }, new MobileButton { Label = "次要操作", Variant = MobileButtonVariant.Tinted }))),
      Section("辅助功能", "",
        new MobileSwitch
        {
          Id = "motion-toggle", Label = "减少动态效果", Description = "保留状态反馈，减少弹簧与位移", Checked = _reduceMotion,
          CheckedChanged = value => { _reduceMotion = value; ApplyTheme(); }
        },
        new MobileSwitch
        {
          Id = "transparency-toggle", Label = "减少透明度", Description = "以实色表面替代玻璃模糊", Checked = _opaque,
          CheckedChanged = value => { _opaque = value; Invalidate(); }
        },
        ActionButton("theme-reset", "恢复默认外观", () => { _dark = false; _accent = "violet"; _reduceMotion = false; _opaque = false; ApplyTheme(); }, MobileButtonVariant.Tinted)),
      Section("关于", "1.0.0",
        Label("AwAUI + AwA.Arc", "section-title"),
        Label("C# 组件演示。玻璃表面由 AwAUI 自绘，非 UIKit 系统材质。", "body-copy"),
        Label("MIT 许可，许可证随应用附带。", "muted tiny")),
      Label("离线可用", "footer-note")
    ]
  };

  private Node AccentOption(string value, string title, string color) => new MobileButton
  {
    Variant = MobileButtonVariant.Plain,
    Class = "swatch" + (_accent == value ? " selected" : ""),
    OnClick = _ => { _accent = value; ApplyTheme(); },
    Rest = new AttributeDictionary { ["id"] = "accent-" + value, ["aria-label"] = title, ["aria-pressed"] = _accent == value ? "true" : "false" },
    Children = [new Div { Class = "swatch-dot", Style = "background-color: " + color }, Label(title, "tiny")]
  };
}
