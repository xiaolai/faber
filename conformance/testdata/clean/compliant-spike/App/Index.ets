@Component
struct Index {
  build() {
    Column({ space: $r('app.float.space_md') }) {
      Text('Faber Studio')
    }
    .width('100%')
    .padding(DSTokens.spaceMd)
  }
}
