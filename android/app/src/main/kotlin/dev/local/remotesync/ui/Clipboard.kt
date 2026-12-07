package dev.local.remotesync.ui

import android.content.ClipData
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.toClipEntry
import kotlinx.coroutines.launch

/** 返回「把整条文字放进剪贴板」的函数。setClipEntry 是挂起函数，所以这里自己带一个协程作用域 */
@Composable
fun rememberTextCopier(): (String) -> Unit {
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    return { text -> scope.launch { clipboard.setClipEntry(ClipData.newPlainText("RemoteSync", text).toClipEntry()) } }
}
