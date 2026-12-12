package dev.local.remotesync.ui

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.text.format.Formatter
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.content.consume
import androidx.compose.foundation.content.contentReceiver
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.InsertDriveFile
import androidx.compose.material.icons.automirrored.outlined.OpenInNew
import androidx.compose.material.icons.automirrored.outlined.Send
import androidx.compose.material.icons.outlined.AddPhotoAlternate
import androidx.compose.material.icons.outlined.AttachFile
import androidx.compose.material.icons.outlined.Cancel
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material.icons.outlined.FolderZip
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.InstallMobile
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.outlined.MusicNote
import androidx.compose.material.icons.outlined.SaveAs
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.chrisbanes.haze.HazeState
import dev.local.remotesync.data.Links
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.MessageAction
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.SendKey
import dev.local.remotesync.data.displayName
import dev.local.remotesync.data.TransferSample
import dev.local.remotesync.data.TransferText
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext

@Composable
fun ChatPane(
    peer: Peer,
    viewModel: AppViewModel,
    onBack: (() -> Unit)?,
    openMessageId: String? = null,
    onOpenRequestConsumed: () -> Unit = {},
) {
    // 切换设备时草稿、滚动位置、缩略图从头开始
    key(peer.id) { ChatPaneContent(peer, viewModel, onBack, openMessageId, onOpenRequestConsumed) }
}

@Composable
private fun ChatPaneContent(
    peer: Peer,
    viewModel: AppViewModel,
    onBack: (() -> Unit)?,
    openMessageId: String?,
    onOpenRequestConsumed: () -> Unit,
) {
    val context = LocalContext.current
    val flow = remember(peer.id) { viewModel.messages(peer.id) }
    // Robolectric 的 Compose 测试用的是不切线程的调度器，数据库线程回来后会直接在它上面写状态。
    // 状态在测量途中被改，LazyColumn 前后拿到的条目表会对不上而越界。钉在主线程；真机本来就只在这里写
    val messages by flow.collectAsStateWithLifecycle(initialValue = emptyList(), context = Dispatchers.Main.immediate)
    val progress by viewModel.progress.collectAsStateWithLifecycle()
    val buckets by viewModel.attachments.collectAsStateWithLifecycle()
    val errors by viewModel.composerError.collectAsStateWithLifecycle()
    val enterToSend by viewModel.enterToSend.collectAsStateWithLifecycle()
    // 草稿跟着会话走，切换设备时互不串，ViewModel 按对端各留一份
    // 输入框必须用 TextFieldState 写法，旧写法接不上内容接收器
    val draft = viewModel.draft(peer.id)
    val sharedTexts by viewModel.sharedText.collectAsStateWithLifecycle()

    val onPicked: (List<Uri>) -> Unit = { uris -> if (uris.isNotEmpty()) viewModel.addAttachments(peer.id, uris) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments(), onPicked)
    // 合约对象在构造时定下多选上限，重组时沿用同一份
    val photoPicker = rememberLauncherForActivityResult(remember { ActivityResultContracts.PickMultipleVisualMedia() }, onPicked)
    val savePicker = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        viewModel.finishExport(result.data?.data)
    }
    val listState = rememberLazyListState()

    // 分享来的文字只在打开这个会话时并入一次，取走就清掉
    LaunchedEffect(peer.id, sharedTexts[peer.id]) {
        val incoming = sharedTexts[peer.id] ?: return@LaunchedEffect
        val current = draft.text.toString()
        draft.edit { replace(0, length, if (current.isBlank()) incoming else "$current\n$incoming") }
        viewModel.takeSharedText(peer.id)
    }

    // 进入时直接落在最新一条。之后本来就在底部、或者新来的一条是自己发的，才跟着滚到底；
    // 只是状态变了、或者对方发来的，不打断正在往上翻的人
    var seenCount by remember { mutableIntStateOf(-1) }
    LaunchedEffect(messages.size, messages.lastOrNull()?.state) {
        val count = messages.size
        if (count == 0) return@LaunchedEffect
        val firstLoad = seenCount < 0
        val grewByOwn = count > seenCount && messages.last().direction == MessageDirection.SENT
        val info = listState.layoutInfo
        val atBottom = info.visibleItemsInfo.lastOrNull()?.index == info.totalItemsCount - 1
        if (firstLoad || (!listState.isScrollInProgress && (atBottom || grewByOwn))) {
            listState.scrollToItem(messages.itemCount() - 1)
        }
        seenCount = count
    }

    // 长按一条消息出操作清单。要写出去的那条消息记在 viewModel 里，保存框开着时界面重建了也不丢
    var menuMessage by remember { mutableStateOf<Message?>(null) }
    val copyText = rememberTextCopier()
    // 正在看大图的文件路径。转屏、切深浅色重建时看图层还开着
    var viewing by rememberSaveable { mutableStateOf<String?>(null) }

    /** 系统还没放行「安装未知应用」，等人点「去设置」 */
    var installGate by remember { mutableStateOf(false) }
    /** 回形针点开的「添加到消息」清单开着 */
    var attachMenu by remember { mutableStateOf(false) }
    val pickFiles: () -> Unit = { picker.launch(arrayOf("*/*")) }
    val pickPhotos: () -> Unit = {
        try {
            photoPicker.launch(PickVisualMediaRequest())
        } catch (none: ActivityNotFoundException) {
            // Android 13 起这个合约启动时不检查机器上有没有系统照片选择器
            pickFiles()
        }
    }
    val openWith: (Message) -> Unit = { startChooser(context, viewModel.openIntent(it), "打开方式", "没有能打开这个文件的应用") }
    val install: (Message) -> Unit = { message ->
        if (viewModel.canInstallApps()) startInstaller(context, viewModel.installIntent(message)) else installGate = true
    }
    // 收到的安装包点一下就是安装，由系统安装器问装不装。自己发的和别的文件照旧挑应用打开
    val openFile: (Message) -> Unit = { message ->
        if (message.isApk && message.direction == MessageDirection.RECEIVED) install(message) else openWith(message)
    }
    // 通知「打开」按钮带来的那条消息：列表异步进库，等读完的第一口。有它就按点气泡的同一条路打开，
    // 没有就是这条消息已经删了，什么都不做；两条路都算用完
    LaunchedEffect(peer.id, openMessageId) {
        if (openMessageId == null) return@LaunchedEffect
        val loaded = flow.first()
        val target = loaded.firstOrNull { it.id == openMessageId && it.direction == MessageDirection.RECEIVED }
        if (target != null) openFile(target)
        onOpenRequestConsumed()
    }
    val openMenu: (Message) -> Unit = { message -> menuMessage = message }
    val saveTo: (Message) -> Unit = { message ->
        val intent = viewModel.startExport(message)
        if (intent == null) fileGone(context) else savePicker.launch(intent)
    }
    val fileNotice by viewModel.fileNotice.collectAsStateWithLifecycle()
    LaunchedEffect(fileNotice) {
        val text = fileNotice ?: return@LaunchedEffect
        Toast.makeText(context, text, Toast.LENGTH_SHORT).show()
        viewModel.takeFileNotice()
    }

    // 发文件时不熄屏：熄屏以后系统会限制联网，传到一半会停。收文件不亮屏，熄屏也能收。
    // 进度要传到 1% 才报上来，慢链路上这一段不短，所以本会话里「发送中」的文件也算；别的会话里的只能靠进度表认
    val view = LocalView.current
    val uploading = progress.isNotEmpty() || messages.any { it.kind == MessageKind.FILE && it.state == MessageState.SENDING }
    DisposableEffect(view, uploading) {
        view.keepScreenOn = uploading
        onDispose { view.keepScreenOn = false }
    }

    // 顶栏和输入栏浮在消息上面，消息从它们下面滚过
    GlassScreen(
        topBar = { haze -> ChatHeader(peer.displayName, peer.addressText, onBack, Modifier.frosted(haze)) },
        bottomBar = { haze ->
            Composer(
                haze = haze,
                draft = draft,
                enterToSend = enterToSend,
                attachments = buckets[peer.id].orEmpty(),
                error = errors[peer.id],
                onAttach = { attachMenu = true },
                onRemove = { viewModel.removeAttachment(peer.id, it) },
                onPasted = { viewModel.addAttachments(peer.id, it) },
                onSend = {
                    val text = draft.text.toString()
                    viewModel.send(peer.id, text) { queued ->
                        if (queued && draft.text.toString() == text) draft.edit { replace(0, length, "") }
                    }
                },
                modifier = Modifier.navigationBarsPadding(),
            )
        },
    ) { padding ->
        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(top = padding.calculateTopPadding() + 8.dp, bottom = padding.calculateBottomPadding() + 8.dp),
        ) {
            itemsIndexed(messages, key = { _, message -> "${message.direction}:${message.id}" }) { index, message ->
                if (messages.opensADay(index)) {
                    DaySeparator(message.createdAt)
                }
                // 文件还在不在只在这一行刚摆出来时问一次盘。文件已经不在的图片按普通文件气泡处理（SPEC §5.5）
                val fileExists = remember(message) { message.kind != MessageKind.FILE || viewModel.fileExists(message) }
                MessageRow(
                    message = message,
                    sample = progress[message.id],
                    fileExists = fileExists,
                    onRetry = { viewModel.retry(message.id) },
                    onOpen = { openFile(message) },
                    onView = { viewing = it },
                    onOpenLink = { openLink(context, it) },
                    onLongClick = if (message.isOnTheWay && message.kind == MessageKind.TEXT) null else ({ openMenu(message) }),
                )
            }
        }
    }

    menuMessage?.let { message ->
        // 清单开着的那一会儿按打开时的文件状态出，不跟着磁盘变
        val fileExists = remember(message) { viewModel.fileExists(message) }
        ActionListDialog(
            title = if (message.kind == MessageKind.TEXT) "消息" else message.fileName ?: "文件",
            actions = message.actions(fileExists).map { action ->
                when (action) {
                    MessageAction.COPY -> Action("复制", Icons.Outlined.ContentCopy) { copyText(message.text.orEmpty()) }
                    MessageAction.INSTALL -> Action("安装", Icons.Outlined.InstallMobile) { install(message) }
                    MessageAction.OPEN -> Action("打开", Icons.AutoMirrored.Outlined.OpenInNew) { openWith(message) }
                    MessageAction.SHARE -> Action("分享", Icons.Outlined.Share) { startChooser(context, viewModel.shareIntent(message), "分享", "没有能分享到的应用") }
                    MessageAction.SAVE_TO -> Action("保存到…", Icons.Outlined.SaveAs) { saveTo(message) }
                    MessageAction.SAVE_TO_GALLERY -> Action("存进相册", Icons.Outlined.AddPhotoAlternate) { viewModel.saveToGallery(message) }
                    MessageAction.DELETE -> Action("删除", Icons.Outlined.Delete) { viewModel.deleteMessage(message) }
                    MessageAction.CANCEL_SEND -> Action("取消发送", Icons.Outlined.Cancel) { viewModel.cancelSend(message) }
                }
            },
            onDismiss = { menuMessage = null },
        )
    }

    if (attachMenu) {
        ActionListDialog(
            title = "添加到消息",
            actions = listOf(
                Action("照片和截图", Icons.Outlined.Image) { pickPhotos() },
                Action("文件", Icons.Outlined.FolderOpen) { pickFiles() },
            ),
            onDismiss = { attachMenu = false },
        )
    }

    if (installGate) {
        ConfirmDialog(
            title = "安装应用",
            text = "系统还不允许 RemoteSync 安装应用。在设置里允许以后，回来再点一次安装包。",
            confirmText = "去设置",
            onConfirm = {
                installGate = false
                openInstallSettings(context)
            },
            onDismiss = { installGate = false },
        )
    }

    viewing?.let { path ->
        ImageViewerDialog(path, onDismiss = { viewing = null })
    }
}

/** 直接交给系统的安装器，不经过选择框：能装安装包的只有它 */
private fun startInstaller(context: Context, intent: Intent?) {
    if (intent == null) {
        fileGone(context)
        return
    }
    try {
        context.startActivity(intent)
    } catch (none: ActivityNotFoundException) {
        Toast.makeText(context, "没有能安装应用的程序", Toast.LENGTH_SHORT).show()
    }
}

private fun openInstallSettings(context: Context) {
    try {
        context.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, "package:${context.packageName}".toUri()))
    } catch (none: ActivityNotFoundException) {
        Toast.makeText(context, "打不开系统的设置，请手动到设置里允许 RemoteSync 安装应用", Toast.LENGTH_LONG).show()
    }
}

/** 这一条消息前面要放日期分隔线 */
private fun List<Message>.opensADay(index: Int): Boolean =
    index == 0 || !TimeText.sameDay(this[index - 1].createdAt, this[index].createdAt)

/** 会话列表的总格数。日期分隔线各占一格，所以不等于消息条数 */
private fun List<Message>.itemCount(): Int = size + indices.count { opensADay(it) }

/** 交给系统挑一个应用来做一件事。[intent] 为 null 表示文件已经不在了 */
private fun startChooser(context: Context, intent: Intent?, title: String, missing: String) {
    if (intent == null) {
        fileGone(context)
        return
    }
    try {
        // 打开时每次让人自己选：按类型交给系统配的默认应用，它不一定打得开 content:// 地址
        context.startActivity(Intent.createChooser(intent, title))
    } catch (none: ActivityNotFoundException) {
        // 不预先查「有没有应用能做」：Android 11 起不声明 queries 的话查出来一律是没有
        Toast.makeText(context, missing, Toast.LENGTH_SHORT).show()
    }
}

private fun fileGone(context: Context) {
    Toast.makeText(context, "文件已经不在了", Toast.LENGTH_SHORT).show()
}

/** 文字气泡里点的网址交给系统打开，默认是浏览器 */
private fun openLink(context: Context, url: String) {
    try {
        context.startActivity(Intent(Intent.ACTION_VIEW, url.toUri()))
    } catch (none: ActivityNotFoundException) {
        Toast.makeText(context, "没有能打开这个链接的应用", Toast.LENGTH_SHORT).show()
    }
}

@Composable
private fun DaySeparator(createdAt: Long) {
    Text(
        TimeText.daySeparator(createdAt),
        style = Type.micro,
        color = Palette.textSecondary,
        textAlign = TextAlign.Center,
        modifier = Modifier.fillMaxWidth().padding(vertical = Metrics.daySeparatorSpacing / 2),
    )
}

@Composable
private fun MessageRow(
    message: Message,
    sample: TransferSample?,
    fileExists: Boolean,
    onRetry: () -> Unit,
    onOpen: () -> Unit,
    onView: (String) -> Unit,
    onOpenLink: (String) -> Unit,
    onLongClick: (() -> Unit)? = null,
) {
    val sent = message.direction == MessageDirection.SENT
    val copy = rememberTextCopier()
    val glass = if (sent) Palette.glassSent else Palette.glassReceived
    Column(
        modifier = Modifier.fillMaxWidth().padding(horizontal = Metrics.chatPadding, vertical = 2.dp),
        horizontalAlignment = if (sent) Alignment.End else Alignment.Start,
    ) {
        // 气泡最宽占这一行的五分之四：长文字折行，短文字仍然贴合内容
        Row(Modifier.fillMaxWidth()) {
            if (sent) Spacer(Modifier.weight(1f))
            Box(Modifier.weight(4f), contentAlignment = if (sent) Alignment.CenterEnd else Alignment.CenterStart) {
                val shape = Metrics.bubbleShape
                if (message.kind == MessageKind.TEXT) {
                    TextBubble(message, sample?.fraction, glass, shape, onCopy = { copy(message.text.orEmpty()) }, onLongClick = onLongClick, text = { BubbleText(message, onOpenLink) })
                } else {
                    FileBubble(message, sample, fileExists, glass, shape, onOpen, onView, onLongClick)
                }
            }
            if (!sent) Spacer(Modifier.weight(1f))
        }
        if (sent && message.state == MessageState.FAILED) {
            Row(Modifier.padding(top = 6.dp, end = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    message.error ?: "发送失败",
                    style = Type.caption,
                    color = Palette.error,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    // 这一行不跟气泡共用限宽，单独封顶，给右边的「重试」留出位置
                    modifier = Modifier.widthIn(max = 280.dp),
                )
                Text(
                    "重试",
                    style = Type.secondaryButton,
                    color = Palette.textPrimary,
                    modifier = Modifier
                        .padding(start = 4.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onRetry)
                        .padding(horizontal = 10.dp, vertical = 4.dp),
                )
            }
        }
    }
}

/** 气泡里的文字。给右下角的状态和时间让出一条位置，折行后每一行的末尾都不压到它们 */
@Composable
private fun BubbleText(message: Message, onOpenLink: (String) -> Unit) {
    // 给右下角的状态和时间让出一条位置，折行后每一行的末尾都不压到它们
    val slot = if (message.direction == MessageDirection.SENT) Metrics.metaSlotSent else Metrics.metaSlotReceived
    val ink = if (message.direction == MessageDirection.SENT) Palette.onLight else Palette.textPrimary
    // 认网址要跑正则，正文和气泡没变就不重新认
    val body = remember(message.text, message.direction) { linkable(message.text.orEmpty(), ink, onOpenLink) }
    // 长按交给气泡上的操作清单，选区和它抢手势，复制整条走清单或气泡里的复制键
    Box(Modifier.padding(end = slot)) {
        Text(body, style = Type.body, color = ink)
    }
}

/** 文字里的网址带下划线，点了交给 onOpenLink。界面里没有彩色，两种气泡里都用正文的字色 */
private fun linkable(text: String, ink: Color, onOpenLink: (String) -> Unit): AnnotatedString {
    // 按住时也写明同一种，链接的颜色只跟气泡走，不交给默认样式
    val look = SpanStyle(color = ink, textDecoration = TextDecoration.Underline)
    val styles = TextLinkStyles(style = look, pressedStyle = look)
    return buildAnnotatedString {
        var cursor = 0
        for (match in Links.find(text)) {
            append(text.substring(cursor, match.start))
            withLink(LinkAnnotation.Clickable(tag = match.url, styles = styles, linkInteractionListener = { onOpenLink(match.url) })) {
                append(text.substring(match.start, match.end))
            }
            cursor = match.end
        }
        append(text.substring(cursor))
    }
}

/** 文字气泡：一张玻璃，状态、时间、复制键占着右下角，和最后一行文字齐平。[onLongClick] 有值时长按弹出消息的操作 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun TextBubble(
    message: Message,
    fraction: Float?,
    glass: List<Color>,
    shape: Shape,
    onCopy: () -> Unit,
    onLongClick: (() -> Unit)?,
    text: @Composable () -> Unit,
) {
    Box(
        Modifier
            .glass(shape, glass)
            .then(
                if (onLongClick == null) {
                    Modifier
                } else {
                    // 点击不做事也不给涟漪：要的是长按，点一下不该有任何反馈
                    Modifier.combinedClickable(
                        interactionSource = null,
                        indication = null,
                        onLongClickLabel = "消息操作",
                        onLongClick = onLongClick,
                        onClick = {},
                    )
                },
            )
            .padding(start = 12.dp, top = 8.dp, end = 10.dp, bottom = 6.dp),
    ) {
        text()
        BubbleMeta(message, fraction, Modifier.align(Alignment.BottomEnd).padding(bottom = 2.dp), onCopy = onCopy)
    }
}

/** 气泡右下角的一行：发出的消息带状态，然后是时间，文字消息再加一枚复制键 */
@Composable
private fun BubbleMeta(message: Message, fraction: Float?, modifier: Modifier = Modifier, omitQueuedIcon: Boolean = false, onCopy: (() -> Unit)? = null) {
    // 浅色玻璃上的次要信息用深灰，深色玻璃上用浅灰
    val muted = if (message.direction == MessageDirection.SENT) Palette.onLightSecondary else Palette.textSecondary
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        if (message.direction == MessageDirection.SENT) StatusSymbol(message, fraction, omitQueuedIcon, muted)
        Text(TimeText.stamp(message.createdAt), style = Type.micro, color = muted)
        if (onCopy != null) {
            SmallIconButton(Icons.Outlined.ContentCopy, "复制", onCopy, boxSize = 16.dp, iconSize = Metrics.bubbleMetaIcon, tint = muted)
        }
    }
}

@Composable
private fun StatusSymbol(message: Message, fraction: Float?, omitQueuedIcon: Boolean, muted: Color) {
    val tint = if (message.state == MessageState.FAILED) Palette.error else muted
    when (message.state) {
        // 文件气泡自己写了「等待发送」，这里不再画时钟
        MessageState.QUEUED -> if (!omitQueuedIcon) {
            Icon(Icons.Outlined.Schedule, contentDescription = "等待发送", Modifier.size(14.dp), tint = tint)
        }
        // 文件气泡里已经有进度条和百分比，这里不重复
        MessageState.SENDING -> if (message.kind == MessageKind.TEXT) {
            Text("${((fraction ?: 0f) * 100).toInt()}%", style = Type.micro, color = tint)
        }
        MessageState.DELIVERED -> Icon(Icons.Outlined.Check, contentDescription = "已送达", Modifier.size(14.dp), tint = tint)
        MessageState.FAILED -> Icon(Icons.Outlined.ErrorOutline, contentDescription = "发送失败", Modifier.size(14.dp), tint = tint)
    }
}

/** 文件气泡：一张玻璃，图标加名称。发送中在名称下面是进度条加一行状态文字，其余时候最后一行是大小或「等待发送」，右端照旧是状态和时间。[onLongClick] 有值时长按弹出对文件的操作 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FileBubble(message: Message, sample: TransferSample?, fileExists: Boolean, glass: List<Color>, shape: Shape, onOpen: () -> Unit, onView: (String) -> Unit, onLongClick: (() -> Unit)?) {
    val sent = message.direction == MessageDirection.SENT
    val delivered = message.state == MessageState.DELIVERED
    val sending = sent && message.state == MessageState.SENDING
    val ink = if (sent) Palette.onLight else Palette.textPrimary
    val muted = if (sent) Palette.onLightSecondary else Palette.textSecondary
    val sizeText = fileSizeText(message.fileSize)
    // 文件还在的图片显示缩略图，点一下是看大图；别的照旧是文件图标，点一下交给系统打开（SPEC §5.5）
    val picture = message.filePath?.takeIf { message.showsPicture(fileExists) }
    val tapLabel = if (picture != null) "看大图" else "打开"
    val open = { picture?.let(onView) ?: onOpen() }
    Box {
        Row(
            modifier = Modifier
                .widthIn(max = Metrics.fileBubbleMaxWidth)
                .glass(shape, glass)
                .then(
                    when {
                        !delivered -> Modifier
                        onLongClick == null -> Modifier.clickable(onClick = open)
                        else -> Modifier.combinedClickable(onClickLabel = tapLabel, onLongClickLabel = "文件操作", onClick = open, onLongClick = onLongClick)
                    },
                )
                .padding(Metrics.bubblePadding),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (picture != null) {
                Thumbnail(picture, Modifier.size(Metrics.thumbnailSize).clip(Metrics.thumbnailShape), placeholder = muted.copy(alpha = 0.25f))
            } else {
                Icon(fileSymbol(message.fileName), contentDescription = null, Modifier.size(32.dp), tint = ink)
            }
            Spacer(Modifier.width(10.dp))
            // 宽度随最长的一行，最后一行的状态和时间才能靠到气泡的右缘
            Column(Modifier.width(IntrinsicSize.Max)) {
                Text(message.fileName ?: "文件", style = Type.body, color = ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (sending) {
                    ProgressBar((sample?.fraction ?: 0f).coerceIn(0f, 1f), Modifier.fillMaxWidth().padding(top = 8.dp))
                }
                Row(Modifier.padding(top = if (sending) 8.dp else 3.dp), verticalAlignment = Alignment.CenterVertically) {
                    val status = when {
                        sending -> TransferText.line(
                            (sample?.fraction ?: 0f).coerceIn(0f, 1f),
                            sample?.bytesPerSecond,
                            sample?.remainingSeconds,
                        )
                        sent && message.state == MessageState.QUEUED -> "等待发送"
                        else -> sizeText
                    }
                    Text(
                        status,
                        style = Type.caption,
                        color = muted,
                        maxLines = 1,
                        softWrap = false,
                        // 这一格的宽度不随内容变，速度一跳气泡才不跟着抖
                        modifier = if (sending) Modifier.widthIn(min = Metrics.transferLineMinWidth) else Modifier,
                    )
                    if (!sending) Spacer(Modifier.width(12.dp))
                    Spacer(Modifier.weight(1f))
                    BubbleMeta(message, sample?.fraction, omitQueuedIcon = true)
                }
            }
        }
        // 还没送达的气泡点一下照旧不响应，长按只出取消发送。挂在盖在上面的透明层上，
        // 挂在气泡自己身上会把文件名和状态并进同一个语义节点，量版式的用例就取不到它们了
        if (!delivered && onLongClick != null) {
            Box(
                Modifier.matchParentSize().combinedClickable(
                    interactionSource = null,
                    indication = null,
                    onLongClickLabel = "文件操作",
                    onLongClick = onLongClick,
                    onClick = {},
                )
            )
        }
    }
}

/** 上传进度：轨道上一段填充，全圆 */
@Composable
private fun ProgressBar(fraction: Float, modifier: Modifier) {
    // 进度条只出现在自己发出的浅色玻璃上，所以用深色
    Box(modifier.height(4.dp).clip(CircleShape).background(Palette.progressTrackOnLight)) {
        Box(Modifier.fillMaxWidth(fraction).fillMaxHeight().background(Palette.progressFillOnLight))
    }
}

/** 按扩展名挑图标，认不出的用通用文件图标 */
private fun fileSymbol(name: String?): ImageVector {
    val extension = name?.substringAfterLast('.', "")?.lowercase().orEmpty()
    return when (extension) {
        "jpg", "jpeg", "png", "gif", "webp", "heic", "bmp" -> Icons.Outlined.Image
        "mp3", "wav", "flac", "aac", "m4a" -> Icons.Outlined.MusicNote
        "mp4", "mov", "mkv", "avi", "webm" -> Icons.Outlined.Movie
        "zip", "rar", "7z", "tar", "gz" -> Icons.Outlined.FolderZip
        else -> Icons.AutoMirrored.Outlined.InsertDriveFile
    }
}

@Composable
private fun fileSizeText(size: Long?): String {
    val context = LocalContext.current
    return size?.let { Formatter.formatShortFileSize(context, it) } ?: ""
}

/** 图片缩略图在后台降采样，回到主线程只画一张小图 */
@Composable
private fun Thumbnail(path: String, modifier: Modifier, placeholder: Color) {
    val decode = LocalDecodeDispatcher.current
    var bitmap by remember(path) { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(path) {
        val decoded = withContext(decode) { decodeSampled(path, 128) }?.asImageBitmap()
        // 钉回主线程再画；Robolectric 的调度器不切线程，IO 上回来会直接在 IO 线程写状态
        withContext(Dispatchers.Main.immediate) { bitmap = decoded }
    }
    val image = bitmap
    if (image == null) {
        Box(modifier.background(placeholder))
    } else {
        Image(image, contentDescription = null, modifier, contentScale = ContentScale.Crop)
    }
}

/** 待发送附件那一格最前面的缩略图。不是图片或者解不出来，照旧是文件图标（SPEC §5.5） */
@Composable
private fun AttachmentThumb(path: String) {
    val decode = LocalDecodeDispatcher.current
    var bitmap by remember(path) { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(path) {
        val decoded = withContext(decode) { decodeSampled(path, 64) }?.asImageBitmap()
        // 钉回主线程再画；Robolectric 的调度器不切线程，IO 上回来会直接在 IO 线程写状态
        withContext(Dispatchers.Main.immediate) { bitmap = decoded }
    }
    val image = bitmap
    if (image == null) {
        Icon(Icons.Outlined.AttachFile, contentDescription = null, tint = Palette.textSecondary, modifier = Modifier.size(Metrics.attachmentIconSize))
    } else {
        Image(
            image,
            contentDescription = null,
            modifier = Modifier.size(Metrics.attachmentIconSize).clip(Metrics.attachmentThumbShape),
            contentScale = ContentScale.Crop,
        )
    }
}

/** 待发送的附件。点整条不删，只有右边的叉才删，免得误触 */
@Composable
private fun AttachmentChip(attachment: PendingAttachment, onRemove: () -> Unit) {
    Row(
        Modifier.pillGlass().padding(start = 12.dp, top = 2.dp, end = 4.dp, bottom = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        AttachmentThumb(attachment.file.path)
        Text(
            attachment.name,
            style = Type.caption,
            color = Palette.textPrimary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(start = 6.dp).widthIn(max = 180.dp),
        )
        SmallIconButton(Icons.Outlined.Close, "移除", onRemove, Modifier.padding(start = 2.dp))
    }
}

/** 附件、出错说明、输入、发送嵌在同一个磨砂玻璃胶囊里。单行时三个键同高，多行时两侧的键贴着最后一行 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Composer(
    haze: HazeState,
    draft: TextFieldState,
    enterToSend: Boolean,
    attachments: List<PendingAttachment>,
    error: String?,
    onAttach: () -> Unit,
    onRemove: (PendingAttachment) -> Unit,
    onPasted: (List<Uri>) -> Unit,
    onSend: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val canSend = draft.text.isNotBlank() || attachments.isNotEmpty()
    // 硬件回车按下时接住的，弹起也要接住，别让输入框收到一个没人按下的弹起
    var enterTaken by remember { mutableStateOf(false) }
    Column(modifier.fillMaxWidth().padding(horizontal = Metrics.chatPadding, vertical = 8.dp)) {
        Column(Modifier.fillMaxWidth().frosted(haze, Metrics.composerShape, highlight = true).padding(5.dp)) {
            // 附件和出错说明排在输入行的上面，底下同样有消息滚过，所以也收在玻璃里
            if (attachments.isNotEmpty()) {
                LazyRow(Modifier.padding(start = 2.dp, top = 2.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    items(attachments, key = { it.id }) { attachment ->
                        AttachmentChip(attachment, onRemove = { onRemove(attachment) })
                    }
                }
                Spacer(Modifier.height(8.dp))
            }
            if (error != null) {
                Text(error, style = Type.caption, color = Palette.error, modifier = Modifier.padding(start = 6.dp, bottom = 6.dp))
            }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Bottom) {
                Box(
                    Modifier.size(Metrics.composerKeySize).clip(CircleShape).clickable(onClick = onAttach),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.Outlined.AttachFile, contentDescription = "添加文件", tint = Palette.textSecondary, modifier = Modifier.size(20.dp))
                }
                BasicTextField(
                    state = draft,
                    modifier = Modifier.weight(1f).contentReceiver { incoming ->
                        val uris = buildList {
                            val clip = incoming.clipEntry.clipData
                            for (index in 0 until clip.itemCount) {
                                clip.getItemAt(index).uri?.let(::add)
                            }
                        }
                        if (uris.isNotEmpty()) onPasted(uris)
                        incoming.consume { it.uri != null }
                    }
                    .onPreviewKeyEvent { event ->
                        when {
                            event.key != Key.Enter && event.key != Key.NumPadEnter -> false
                            event.type == KeyEventType.KeyDown -> {
                                val command = event.isCtrlPressed || event.isMetaPressed
                                val composing = draft.composition != null
                                when {
                                    SendKey.sends(enterToSend, command, event.isShiftPressed, composing) -> {
                                        onSend()
                                        enterTaken = true
                                        true
                                    }
                                    SendKey.breaksLine(enterToSend, command, event.isShiftPressed, composing) -> {
                                        // replace 以后选区套在插进去的换行上，要把光标挪到它后面
                                        draft.edit {
                                            replace(selection.min, selection.max, "\n")
                                            selection = TextRange(selection.max)
                                        }
                                        enterTaken = true
                                        true
                                    }
                                    else -> false
                                }
                            }
                            event.type == KeyEventType.KeyUp -> {
                                val caught = enterTaken
                                enterTaken = false
                                caught
                            }
                            else -> false
                        }
                    },
                    keyboardOptions = KeyboardOptions(imeAction = if (enterToSend) ImeAction.Send else ImeAction.Default),
                    // 组字中回车交给输入法，不发送
                    onKeyboardAction = { if (draft.composition == null) onSend() },
                    textStyle = Type.input.copy(color = Palette.textPrimary),
                    cursorBrush = SolidColor(Palette.textPrimary),
                    lineLimits = TextFieldLineLimits.MultiLine(maxHeightInLines = 6),
                    decorator = { field ->
                        Box(
                            Modifier.padding(horizontal = 10.dp, vertical = 9.dp).heightIn(min = 20.dp),
                            contentAlignment = Alignment.CenterStart,
                        ) {
                            if (draft.text.isEmpty()) {
                                Text("输入消息", style = Type.input, color = Palette.textTertiary, maxLines = 1)
                            }
                            field()
                        }
                    },
                )
                // 有东西可发时发送键才点亮
                Box(
                    Modifier
                        .size(Metrics.composerKeySize)
                        .clip(CircleShape)
                        .background(if (canSend) Palette.light else Color.Transparent)
                        .clickable(enabled = canSend, onClick = onSend),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        Icons.AutoMirrored.Outlined.Send,
                        contentDescription = "发送",
                        tint = if (canSend) Palette.onLight else Palette.textTertiary,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
        }
    }
}
