package dev.local.remotesync.ui

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.text.format.Formatter
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.InsertDriveFile
import androidx.compose.material.icons.automirrored.outlined.Send
import androidx.compose.material.icons.outlined.AttachFile
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.FolderZip
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.outlined.MusicNote
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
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
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@Composable
fun ChatPane(peer: Peer, viewModel: AppViewModel, onBack: (() -> Unit)?) {
    // 切换设备时草稿、滚动位置、缩略图从头开始
    key(peer.id) { ChatPaneContent(peer, viewModel, onBack) }
}

@Composable
private fun ChatPaneContent(peer: Peer, viewModel: AppViewModel, onBack: (() -> Unit)?) {
    val context = LocalContext.current
    val flow = remember(peer.id) { viewModel.messages(peer.id) }
    // Robolectric 的 Compose 测试用的是不切线程的调度器，数据库线程回来后会直接在它上面写状态。
    // 状态在测量途中被改，LazyColumn 前后拿到的条目表会对不上而越界。钉在主线程；真机本来就只在这里写
    val messages by flow.collectAsStateWithLifecycle(initialValue = emptyList(), context = Dispatchers.Main.immediate)
    val progress by viewModel.progress.collectAsStateWithLifecycle()
    val buckets by viewModel.attachments.collectAsStateWithLifecycle()
    val errors by viewModel.composerError.collectAsStateWithLifecycle()
    // 草稿跟着会话走，切换设备时互不串
    var draft by rememberSaveable(peer.id) { mutableStateOf("") }
    val sharedTexts by viewModel.sharedText.collectAsStateWithLifecycle()

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) viewModel.addAttachments(peer.id, uris)
    }
    val listState = rememberLazyListState()

    // 分享来的文字只在打开这个会话时并入一次，取走就清掉
    LaunchedEffect(peer.id, sharedTexts[peer.id]) {
        val incoming = sharedTexts[peer.id] ?: return@LaunchedEffect
        draft = if (draft.isBlank()) incoming else "$draft\n$incoming"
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

    // 顶栏和输入栏浮在消息上面，消息从它们下面滚过
    GlassScreen(
        topBar = { haze -> ChatHeader(peer.name, peer.addressText, onBack, Modifier.frosted(haze)) },
        bottomBar = { haze ->
            Composer(
                haze = haze,
                draft = draft,
                onDraft = { draft = it },
                attachments = buckets[peer.id].orEmpty(),
                error = errors[peer.id],
                onAttach = { picker.launch(arrayOf("*/*")) },
                onRemove = { viewModel.removeAttachment(peer.id, it) },
                onSend = {
                    val text = draft
                    viewModel.send(peer.id, text) { queued -> if (queued && draft == text) draft = "" }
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
                MessageRow(
                    message = message,
                    fraction = progress[message.id],
                    onRetry = { viewModel.retry(message.id) },
                    onOpen = { openFile(context, viewModel.openIntent(message)) },
                    onOpenLink = { openLink(context, it) },
                )
            }
        }
    }
}

/** 这一条消息前面要放日期分隔线 */
private fun List<Message>.opensADay(index: Int): Boolean =
    index == 0 || !TimeText.sameDay(this[index - 1].createdAt, this[index].createdAt)

/** 会话列表的总格数。日期分隔线各占一格，所以不等于消息条数 */
private fun List<Message>.itemCount(): Int = size + indices.count { opensADay(it) }

private fun openFile(context: Context, intent: Intent?) {
    if (intent == null) {
        Toast.makeText(context, "文件已经不在了", Toast.LENGTH_SHORT).show()
        return
    }
    try {
        // 按类型交给系统挑的默认应用不一定打得开 content:// 地址，每次让人自己选
        context.startActivity(Intent.createChooser(intent, "打开方式"))
    } catch (none: ActivityNotFoundException) {
        // 不预先查「有没有应用能打开」：Android 11 起不声明 queries 的话查出来一律是没有
        Toast.makeText(context, "没有能打开这个文件的应用", Toast.LENGTH_SHORT).show()
    }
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
    fraction: Float?,
    onRetry: () -> Unit,
    onOpen: () -> Unit,
    onOpenLink: (String) -> Unit,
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
                    TextBubble(message, fraction, glass, shape, onCopy = { copy(message.text.orEmpty()) }, text = { BubbleText(message, onOpenLink) })
                } else {
                    FileBubble(message, fraction, glass, shape, onOpen)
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
    val text: @Composable () -> Unit = { Text(body, style = Type.body, color = ink) }
    // 让位的那一条放在盒子的内边距上，不进选中区。放进选中区的话，点它会落到选中容器，点不到旁边复制键伸过来的触达区
    Box(Modifier.padding(end = slot)) {
        // 收到的文字要能选中复制；自己发的选中会和长按菜单抢手势，不开
        if (message.direction == MessageDirection.SENT) text() else SelectionContainer { text() }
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

/** 文字气泡：一张玻璃，状态、时间、复制键占着右下角，和最后一行文字齐平 */
@Composable
private fun TextBubble(
    message: Message,
    fraction: Float?,
    glass: List<Color>,
    shape: Shape,
    onCopy: () -> Unit,
    text: @Composable () -> Unit,
) {
    Box(Modifier.glass(shape, glass).padding(start = 12.dp, top = 8.dp, end = 10.dp, bottom = 6.dp)) {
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

/** 文件气泡：一张玻璃，图标加名称，最后一行是大小或进度，右端是状态和时间 */
@Composable
private fun FileBubble(message: Message, fraction: Float?, glass: List<Color>, shape: Shape, onOpen: () -> Unit) {
    val sent = message.direction == MessageDirection.SENT
    val delivered = message.state == MessageState.DELIVERED
    val path = message.filePath
    val ink = if (sent) Palette.onLight else Palette.textPrimary
    val muted = if (sent) Palette.onLightSecondary else Palette.textSecondary
    val sizeText = fileSizeText(message.fileSize)
    Row(
        modifier = Modifier
            .widthIn(max = Metrics.fileBubbleMaxWidth)
            .glass(shape, glass)
            .then(if (delivered) Modifier.clickable(onClick = onOpen) else Modifier)
            .padding(Metrics.bubblePadding),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (message.isImage && path != null && delivered) {
            Thumbnail(path, Modifier.size(Metrics.thumbnailSize).clip(Metrics.thumbnailShape), placeholder = muted.copy(alpha = 0.25f))
        } else {
            Icon(fileSymbol(message.fileName), contentDescription = null, Modifier.size(32.dp), tint = ink)
        }
        Spacer(Modifier.width(10.dp))
        // 宽度随最长的一行，最后一行的状态和时间才能靠到气泡的右缘
        Column(Modifier.width(IntrinsicSize.Max)) {
            Text(message.fileName ?: "文件", style = Type.body, color = ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Row(Modifier.padding(top = 3.dp), verticalAlignment = Alignment.CenterVertically) {
                when (message.state) {
                    MessageState.QUEUED -> if (sent) Text("等待发送", style = Type.caption, color = muted) else Text(sizeText, style = Type.caption, color = muted)
                    MessageState.SENDING -> if (sent) {
                        ProgressBar((fraction ?: 0f).coerceIn(0f, 1f), Modifier.width(140.dp))
                        Spacer(Modifier.width(8.dp))
                        Text("${((fraction ?: 0f) * 100).toInt()}%", style = Type.caption, color = muted)
                    } else Text(sizeText, style = Type.caption, color = muted)
                    else -> Text(sizeText, style = Type.caption, color = muted)
                }
                Spacer(Modifier.width(12.dp))
                Spacer(Modifier.weight(1f))
                BubbleMeta(message, fraction, omitQueuedIcon = true)
            }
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
    var bitmap by remember(path) { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(path) {
        bitmap = withContext(Dispatchers.IO) { decodeSampled(path, 128) }?.asImageBitmap()
    }
    val image = bitmap
    if (image == null) {
        Box(modifier.background(placeholder))
    } else {
        Image(image, contentDescription = null, modifier, contentScale = ContentScale.Crop)
    }
}

private fun decodeSampled(path: String, edge: Int): Bitmap? = runCatching {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(path, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    var sample = 1
    while (bounds.outWidth / (sample * 2) >= edge && bounds.outHeight / (sample * 2) >= edge) sample *= 2
    BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
}.getOrNull()

/** 待发送的附件。点整条不删，只有右边的叉才删，免得误触 */
@Composable
private fun AttachmentChip(attachment: PendingAttachment, onRemove: () -> Unit) {
    Row(
        Modifier.pillGlass().padding(start = 12.dp, top = 2.dp, end = 4.dp, bottom = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Outlined.AttachFile, contentDescription = null, tint = Palette.textSecondary, modifier = Modifier.size(16.dp))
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
@Composable
private fun Composer(
    haze: HazeState,
    draft: String,
    onDraft: (String) -> Unit,
    attachments: List<PendingAttachment>,
    error: String?,
    onAttach: () -> Unit,
    onRemove: (PendingAttachment) -> Unit,
    onSend: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val canSend = draft.isNotBlank() || attachments.isNotEmpty()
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
                    value = draft,
                    onValueChange = onDraft,
                    modifier = Modifier.weight(1f),
                    textStyle = Type.input.copy(color = Palette.textPrimary),
                    cursorBrush = SolidColor(Palette.textPrimary),
                    maxLines = 6,
                    decorationBox = { field ->
                        Box(
                            Modifier.padding(horizontal = 10.dp, vertical = 9.dp).heightIn(min = 20.dp),
                            contentAlignment = Alignment.CenterStart,
                        ) {
                            if (draft.isEmpty()) {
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
