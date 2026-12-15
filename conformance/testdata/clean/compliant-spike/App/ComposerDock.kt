@Composable
fun ComposerDock() {
    Row(
        modifier = Modifier
            .navigationBarsPadding()
            .imePadding()
            .padding(DSTokens.spaceMd)
    ) {
        IconButton(onClick = {}) {
            Icon(Icons.Default.Send, contentDescription = "Send")
        }
    }
}
