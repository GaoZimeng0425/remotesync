package dev.local.remotesync

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.graphics.Color
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import dev.local.remotesync.service.ReceiveService
import dev.local.remotesync.ui.AppViewModel
import dev.local.remotesync.ui.MainScreen
import dev.local.remotesync.ui.RemoteSyncTheme
import kotlinx.coroutines.flow.MutableStateFlow

class MainActivity : ComponentActivity() {
    private val graph: Graph
        get() = (application as RemoteSyncApp).graph

    private val viewModel: AppViewModel by viewModels { AppViewModelFactory(graph) }

    private val openRequest = MutableStateFlow<OpenRequest?>(null)
    private var shareGuard = ShareGuard.restore(null)
    /** 通知上点过「打开」的那条消息。界面重建时系统照着当初那份意图重来一遍，同一条不能再打开一次 */
    private var handledOpenMessageId: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 界面固定是深色，系统栏的图标不能跟着系统的浅色外观变成深色
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
        )
        shareGuard = ShareGuard.restore(savedInstanceState)
        handledOpenMessageId = savedInstanceState?.getString(STATE_OPEN_MESSAGE)
        handleIntent(intent)
        setContent {
            RemoteSyncTheme {
                val open by openRequest.collectAsState()
                // 横屏时导航栏可能在侧面，只补左右的安全边距；上下的由各页面的顶栏和输入区自己处理
                Column(
                    Modifier
                        .fillMaxSize()
                        .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))
                        .imePadding()
                ) {
                    MainScreen(viewModel, open) { openRequest.value = null }
                }
                NotificationPermissionRequest()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    /** 通知与系统分享两条路都走这里 */
    private fun handleIntent(intent: Intent?) {
        if (intent == null) return
        intent.getStringExtra(EXTRA_PEER_ID)?.let { peerId ->
            val messageId = intent.getStringExtra(EXTRA_MESSAGE_ID)?.takeIf { it != handledOpenMessageId }
            if (messageId != null) {
                handledOpenMessageId = messageId
                NotificationManagerCompat.from(this).cancel(messageId.hashCode())
            }
            openRequest.value = OpenRequest(peerId, messageId)
        }
        val shared = intent.sharedContent()
        if (shared == null) {
            // 沿用旧行为：把 Activity 的 Intent 换成新来的
            setIntent(intent)
            return
        }
        setIntent(Intent(this, MainActivity::class.java))
        // setIntent 换掉的那份不保证跟着 Activity 重建回来，靠指纹认出已经加过的分享
        if (!shareGuard.admit(shared)) return
        val peerId = viewModel.share(shared.uris, shared.text)
        if (peerId == null) {
            Toast.makeText(this, "还没有已配对的设备，先添加设备再分享", Toast.LENGTH_LONG).show()
        } else {
            openRequest.value = OpenRequest(peerId)
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        shareGuard.save(outState)
        handledOpenMessageId?.let { outState.putString(STATE_OPEN_MESSAGE, it) }
    }

    override fun onStart() {
        super.onStart()
        // 只有界面在前台时才可能弹配对确认框
        graph.onActivityStarted()
        // 打开应用即开始接收。服务已经在跑时重复启动没有副作用，被系统停掉后回到这里会重新拉起
        ContextCompat.startForegroundService(this, Intent(this, ReceiveService::class.java))
    }

    override fun onStop() {
        graph.onActivityStopped()
        super.onStop()
    }

    companion object {
        const val EXTRA_PEER_ID = "peer_id"
        const val EXTRA_MESSAGE_ID = "message_id"
        const val ACTION_OPEN_FILE = "dev.local.remotesync.action.NOTICE_OPEN_FILE"
        private const val STATE_OPEN_MESSAGE = "handled_open_message"
    }
}

/** 从通知或系统分享进来时要打开的会话。故意不按内容判等，每次请求都是新对象，同一个会话连开两次也各触发一次 */
class OpenRequest(val peerId: String, val openMessageId: String? = null)

/** 认出已经加进待发送的那份分享。Activity 重建时系统送来的可能还是最初那份 Intent，靠指纹把它认出来 */
internal class ShareGuard private constructor(private var handled: Int?) {
    /** 这份分享没加过时返回 true，并记下它 */
    fun admit(shared: SharedContent): Boolean {
        if (shared.hashCode() == handled) return false
        handled = shared.hashCode()
        return true
    }

    fun save(outState: Bundle) {
        handled?.let { outState.putInt(STATE_KEY, it) }
    }

    companion object {
        private const val STATE_KEY = "handled_share"

        fun restore(state: Bundle?): ShareGuard = ShareGuard(
            if (state?.containsKey(STATE_KEY) == true) state.getInt(STATE_KEY) else null,
        )
    }
}

/** 系统分享进来的内容：文件与文字都可能有，两样都空就不算一次分享 */
internal data class SharedContent(val uris: List<Uri>, val text: String?)

/** EXTRA_STREAM 规范上单个是 Uri、多个是列表，塞反的也尽量读出来，不抛异常 */
internal fun Intent.sharedContent(): SharedContent? {
    if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return null
    val uris = ArrayList<Uri>()
    when (val stream = extras?.get(Intent.EXTRA_STREAM)) {
        is Uri -> uris.add(stream)
        is List<*> -> uris.addAll(stream.filterIsInstance<Uri>())
    }
    val text = getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.takeUnless { it.isBlank() }
    if (uris.isEmpty() && text == null) return null
    return SharedContent(uris, text)
}

class AppViewModelFactory(private val graph: Graph) : ViewModelProvider.Factory {
    @Suppress("UNCHECKED_CAST")
    override fun <T : ViewModel> create(modelClass: Class<T>): T = AppViewModel(graph) as T
}

@Composable
private fun NotificationPermissionRequest() {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
    val context = LocalContext.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { }
    LaunchedEffect(Unit) {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            launcher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }
}
