// Faber HarmonyOS NEXT ArkUI (API 12+) Compile Probe
// Verifies Navigation/SideBarContainer adaptive layout, $r('sys.*') resources,
// and XPL-002 safe-area handling.

export class FaberHarmonyProbeTokens {
  static readonly SPACE_MD: number = 16;
  static readonly SPACE_SM: number = 8;
}

@Entry
@Component
struct FaberHarmonyAdaptiveProbe {
  @State selectedTab: string = 'Overview';
  @State currentBreakpoint: string = 'lg';

  build() {
    SideBarContainer(
      this.currentBreakpoint === 'sm'
        ? SideBarContainerType.Overlay
        : SideBarContainerType.Embed
    ) {
      Column({ space: FaberHarmonyProbeTokens.SPACE_SM }) {
        Text('Faber Probe')
          .fontSize($r('sys.float.ohos_id_text_size_headline8'))
          .fontColor($r('sys.color.ohos_id_color_text_primary'))
        Button('Overview')
          .accessibilityText('Overview Navigation')
          .onClick(() => {
            this.selectedTab = 'Overview';
          })
        Button('Tokens')
          .accessibilityText('Tokens Navigation')
          .onClick(() => {
            this.selectedTab = 'Tokens';
          })
      }
      .padding(FaberHarmonyProbeTokens.SPACE_MD)
      .backgroundColor($r('sys.color.ohos_id_color_sub_background'))

      Column({ space: FaberHarmonyProbeTokens.SPACE_MD }) {
        Text(this.selectedTab)
          .fontSize($r('sys.float.ohos_id_text_size_headline7'))
          .fontColor($r('sys.color.ohos_id_color_text_primary'))
        Text('HarmonyOS NEXT ArkUI API 12+ Adaptive Surface')
          .fontSize($r('sys.float.ohos_id_text_size_body1'))
          .fontColor($r('sys.color.ohos_id_color_text_secondary'))
      }
      .width('100%')
      .height('100%')
      .padding(FaberHarmonyProbeTokens.SPACE_MD)
      .backgroundColor($r('sys.color.ohos_id_color_background'))
    }
    .width('100%')
    .height('100%')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
