package dev.local.remotesync.ui

import android.net.Uri
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.DeleteSweep
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.PersonAdd
import androidx.compose.material.icons.outlined.PersonRemove
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import dev.local.remotelink.core.HostName
import dev.local.remotesync.OpenRequest
import dev.local.remotesync.data.Message
import dev.local.remotesync.data.PairCode
import dev.local.remotesync.data.MessageDirection
import dev.local.remotesync.data.MessageKind
import dev.local.remotesync.data.MessageState
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.displayName
import dev.local.remotesync.net.PairingCoordinator
import dev.local.remotesync.net.ServerState

private object Routes {
    const val DEVICES = "devices"
    const val HOME = "home"
    const val ADD = "add"
    const val ADD_WITH_CODE = "add?host={host}&port={port}&hosts={hosts}&name={name}"
    const val SCAN = "scan"
    const val SETTINGS = "settings"
    fun chat(peerId: String) = "chat/$peerId"

    /** 路由参数会被当 URL 解析，中文和特殊字符要先编码 */
    fun add(code: PairCode): String = buildString {
        append("add?host=${Uri.encode(code.host)}&port=${code.port}")
        if (code.hosts.isNotEmpty()) append("&hosts=${Uri.encode(code.hosts.joinToString(","))}")
        code.deviceName?.let { append("&name=${Uri.encode(it)}") }
    }
}

/** 宽度不小于 720dp 时左边设备列表、右边会话；窄屏靠导航切换 */
@Composable
fun MainScreen(viewModel: AppViewModel, openRequest: OpenRequest?, onOpenRequestConsumed: () -> Unit = {}) {
    val rows by viewModel.rows.collectAsStateWithLifecycle()
    val peers by viewModel.peers.collectAsStateWithLifecycle()
    val serverState by viewModel.serverState.collectAsStateWithLifecycle()
    val pending by viewModel.pendingPairing.collectAsStateWithLifecycle()
    val selected by viewModel.selected.collectAsStateWithLifecycle()
    val paired by viewModel.paired.collectAsStateWithLifecycle()
    val removalNotice by viewModel.removalNotice.collectAsStateWithLifecycle()
    val deleteNotice by viewModel.deleteNotice.collectAsStateWithLifecycle()
    val renameNotice by viewModel.renameNotice.collectAsStateWithLifecycle()
    val twoPane = with(LocalDensity.current) { LocalWindowInfo.current.containerSize.width.toDp() } >= Metrics.twoPaneMinWidth

    val single = rememberNavController()
    val detail = rememberNavController()
    var removing by remember { mutableStateOf<Peer?>(null) }
    var clearing by remember { mutableStateOf<Peer?>(null) }
    var deviceMenu by remember { mutableStateOf<Peer?>(null) }
    var renaming by remember { mutableStateOf<Peer?>(null) }
    var renameInput by remember { mutableStateOf("") }

    fun openSession(peerId: String) {
        viewModel.select(peerId)
        if (twoPane) {
            // 已经停在会话页就只换选中项：重新导航会重建 HOME，会话要滚回底部
            if (detail.currentBackStackEntry?.destination?.route != Routes.HOME) {
                detail.navigate(Routes.HOME) { popUpTo(Routes.HOME) { inclusive = true } }
            }
        } else {
            // 栈顶已经是这个会话就不要再叠一页
            if (single.currentBackStackEntry?.arguments?.getString("peerId") != peerId) {
                single.navigate(Routes.chat(peerId))
            }
        }
    }
    // 从通知或系统分享进来：选中那台设备并打开它的会话
    LaunchedEffect(openRequest) {
        openRequest?.let { openSession(it.peerId) }
    }
    LaunchedEffect(paired) {
        if (paired > 0) (if (twoPane) detail else single).popBackStack()
    }
    val onOpen: (PeerRow) -> Unit = { row -> openSession(row.peer.id) }
    val onDeviceMenu: (Peer) -> Unit = { deviceMenu = it }

    if (twoPane) {
        Row(Modifier.fillMaxSize()) {
            Box(Modifier.fillMaxHeight().weight(0.36f)) {
                DevicePane(rows, serverState, selected, onOpen, onAdd = { detail.navigate(Routes.ADD) },
                    onSettings = { detail.navigate(Routes.SETTINGS) }, onDeviceMenu = onDeviceMenu)
            }
            NavHostSnap(detail, startDestination = Routes.HOME, modifier = Modifier.fillMaxHeight().weight(0.64f)) {
                composable(Routes.HOME) {
                    val peer = peers.firstOrNull { it.id == selected }
                    when {
                        // 一台设备都没有时左边已经说了怎么添加，右边只铺光晕，两栏看起来是一整块
                        peers.isEmpty() -> EmptyDetail()
                        peer == null -> EmptyDetail("从左边选一台设备开始会话")
                        else -> ChatPane(
                            peer, viewModel, onBack = null,
                            openMessageId = openRequest?.takeIf { it.peerId == peer.id }?.openMessageId,
                            onOpenRequestConsumed = onOpenRequestConsumed,
                        )
                    }
                }
                secondaryRoutes(detail, viewModel)
            }
        }
    } else {
        NavHostSnap(single, startDestination = Routes.DEVICES) {
            composable(Routes.DEVICES) {
                DevicePane(rows, serverState, null, onOpen, onAdd = { single.navigate(Routes.ADD) },
                    onSettings = { single.navigate(Routes.SETTINGS) }, onDeviceMenu = onDeviceMenu)
            }
            composable("chat/{peerId}") { entry ->
                val peer = peers.firstOrNull { it.id == entry.arguments?.getString("peerId") }
                if (peer == null) {
                    // 会话开着的时候设备被移除了
                    LaunchedEffect(Unit) { single.popBackStack() }
                } else {
                    ChatPane(
                        peer, viewModel, onBack = { single.popBackStack() },
                        openMessageId = openRequest?.takeIf { it.peerId == peer.id }?.openMessageId,
                        onOpenRequestConsumed = onOpenRequestConsumed,
                    )
                }
            }
            secondaryRoutes(single, viewModel)
        }
    }

    pending?.let {
        // 令牌对得上已有记录就是配对过的设备换了地址（SPEC §3.4）：第二句换成新旧地址的说明。
        // 地址用规范形式，双栈监听下 IPv4 来源带着 ::ffff: 前缀，不原样给用户看（SPEC §5.5）
        val address = HostName.canonical(it.remoteAddress)
        val text = if (it.known == null) {
            "来自 $address。同意后双方可以互发文字和文件。"
        } else {
            "来自 $address。它之前和这台设备配对过，" +
                "地址从 ${it.known.host} 变成了 $address。" +
                "同意后按新的地址更新它，会话记录和别名都留着。"
        }
        ConfirmDialog(
            title = "「${it.request.deviceName}」请求配对",
            text = text,
            confirmText = "同意",
            onConfirm = { viewModel.resolvePairing(true) },
            onDismiss = { viewModel.resolvePairing(false) },
        )
    }
    removing?.let { peer ->
        ConfirmDialog(
            title = "移除「${peer.displayName}」？",
            text = "会话记录和收到的文件都会删掉，对方那边的记录不受影响。" +
                "对方仍持有这台设备的访问令牌，要彻底拒绝它，请在设置里重新生成令牌。",
            confirmText = "移除",
            onConfirm = {
                viewModel.removePeer(peer)
                removing = null
            },
            onDismiss = { removing = null },
            confirmDanger = true,
        )
    }
    deviceMenu?.let { peer ->
        // 会话里一条消息都没有时没有可清空的，不列这一行
        val empty = rows.firstOrNull { it.peer.id == peer.id }?.latest == null
        ActionListDialog(
            title = peer.displayName,
            actions = listOfNotNull(
                Action("改名", Icons.Outlined.Edit) {
                    renameInput = peer.displayName
                    renaming = peer
                },
                if (empty) null else Action("清空会话", Icons.Outlined.DeleteSweep) { clearing = peer },
                Action("移除设备", Icons.Outlined.PersonRemove) { removing = peer },
            ),
            onDismiss = { deviceMenu = null },
        )
    }
    clearing?.let { peer ->
        ConfirmDialog(
            title = "清空与「${peer.displayName}」的会话？",
            text = "本机上这个会话的消息和收到的文件会删除，正在发送的消息会留下。对方那边的记录不受影响。",
            confirmText = "清空",
            onConfirm = {
                viewModel.clearConversation(peer.id)
                clearing = null
            },
            onDismiss = { clearing = null },
            confirmDanger = true,
        )
    }
    removalNotice?.let { text ->
        NoticeDialog(title = "移除设备", text = text, onDismiss = viewModel::dismissRemovalNotice)
    }
    renaming?.let { peer ->
        InputDialog(
            title = "给「${peer.displayName}」起个名字",
            label = "名字",
            value = renameInput,
            onValueChange = { renameInput = it },
            confirmText = "好",
            onConfirm = {
                viewModel.renamePeer(peer, renameInput)
                renaming = null
            },
            onDismiss = { renaming = null },
        )
    }
    renameNotice?.let { text ->
        NoticeDialog(title = "改名", text = text, onDismiss = viewModel::dismissRenameNotice)
    }
    deleteNotice?.let { notice ->
        NoticeDialog(title = notice.title, text = notice.text, onDismiss = viewModel::dismissDeleteNotice)
    }
}

/** 页面切换不加转场（SPEC §5.1） */
@Composable
private fun NavHostSnap(
    navController: NavHostController,
    startDestination: String,
    modifier: Modifier = Modifier,
    builder: NavGraphBuilder.() -> Unit,
) {
    NavHost(
        navController = navController,
        startDestination = startDestination,
        modifier = modifier,
        enterTransition = { EnterTransition.None },
        exitTransition = { ExitTransition.None },
        popEnterTransition = { EnterTransition.None },
        popExitTransition = { ExitTransition.None },
        builder = builder,
    )
}

/** 添加设备、扫码、设置三页在单栏双栏下都一样 */
private fun NavGraphBuilder.secondaryRoutes(nav: NavHostController, viewModel: AppViewModel) {
    composable(Routes.ADD_WITH_CODE) { entry ->
        AddPeerScreen(
            viewModel,
            onBack = { nav.popBackStack() },
            onScan = { nav.navigate(Routes.SCAN) },
            scannedHost = entry.arguments?.getString("host"),
            scannedPort = entry.arguments?.getString("port")?.toIntOrNull(),
            scannedName = entry.arguments?.getString("name"),
            scannedHosts = entry.arguments?.getString("hosts")?.split(",").orEmpty(),
        )
    }
    composable(Routes.SCAN) {
        ScanPairScreen(
            onBack = { nav.popBackStack() },
            // 换掉栈里的添加页：配对成功时配一次回退就够了
            onScanned = { code ->
                nav.navigate(Routes.add(code)) {
                    popUpTo(Routes.ADD_WITH_CODE) { inclusive = true }
                }
            },
        )
    }
    composable(Routes.SETTINGS) { SettingsScreen(viewModel, onBack = { nav.popBackStack() }) }
}

@Composable
private fun DevicePane(
    rows: List<PeerRow>,
    serverState: ServerState,
    selectedPeerId: String?,
    onOpen: (PeerRow) -> Unit,
    onAdd: () -> Unit,
    onSettings: () -> Unit,
    onDeviceMenu: (Peer) -> Unit,
) {
    // 顶栏浮在设备列表上面，列表从它下面滚过
    GlassScreen(
        topBar = { haze ->
            ScreenHeader(
                "RemoteSync",
                modifier = Modifier.frosted(haze),
                actions = {
                    IconButton(onClick = onAdd) {
                        Icon(Icons.Outlined.PersonAdd, contentDescription = "添加设备", tint = Palette.textSecondary)
                    }
                    IconButton(onClick = onSettings) {
                        Icon(Icons.Outlined.Settings, contentDescription = "设置", tint = Palette.textSecondary)
                    }
                },
            )
        },
    ) { padding ->
        if (rows.isEmpty()) {
            EmptyState(
                "还没有配对的设备",
                detail = "点右上角的「添加设备」，填对方设置里显示的「本机地址」。",
                modifier = Modifier.padding(padding),
            )
        } else {
            LazyColumn(contentPadding = PaddingValues(top = padding.calculateTopPadding() + 4.dp, bottom = padding.calculateBottomPadding() + 12.dp)) {
                (serverState as? ServerState.Failed)?.let { failed ->
                    item(key = "status") { StatusBanner(failed.message, onSettings) }
                }
                items(rows, key = { it.peer.id }) { row ->
                    DeviceRow(row, selected = row.peer.id == selectedPeerId, onOpen = { onOpen(row) }, onDeviceMenu = { onDeviceMenu(row.peer) })
                }
            }
        }
    }
}

@Composable
private fun DeviceRow(row: PeerRow, selected: Boolean, onOpen: () -> Unit, onDeviceMenu: () -> Unit) {
    RowCard(selected = selected, onClick = onOpen, onLongClick = onDeviceMenu) {
        Avatar(row.peer.name)
        Spacer(Modifier.width(13.dp))
        Column(Modifier.weight(1f)) {
            Text(row.peer.displayName, style = Type.rowTitle, color = Palette.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(
                preview(row.latest),
                style = Type.caption,
                color = Palette.textSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = 3.dp),
            )
        }
        row.latest?.let {
            Spacer(Modifier.width(8.dp))
            Text(TimeText.listStamp(it.createdAt), style = Type.micro, color = Palette.textSecondary)
        }
    }
}

/** 设备列表里最后一条消息的一句话预览 */
private fun preview(message: Message?): String {
    if (message == null) return "还没有消息"
    val body = if (message.kind == MessageKind.FILE) "[文件] ${message.fileName ?: "文件"}" else message.text.orEmpty()
    return when {
        message.direction == MessageDirection.SENT && message.state == MessageState.FAILED -> "发送失败：$body"
        message.direction == MessageDirection.SENT -> "我：$body"
        else -> body
    }
}

/** 接收失败时的横幅：卡片底加一枚失败色的小图标，不大面积铺红 */
@Composable
private fun StatusBanner(message: String, onSettings: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .padding(Metrics.rowCardOuter)
            .glass(Metrics.rowCardShape)
            .padding(start = 14.dp, top = 6.dp, end = 6.dp, bottom = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Outlined.ErrorOutline, contentDescription = null, tint = Palette.error, modifier = Modifier.size(18.dp))
        Text(message, style = Type.note, color = Palette.textPrimary, modifier = Modifier.weight(1f).padding(start = 10.dp))
        Text(
            "设置",
            style = Type.secondaryButton,
            color = Palette.textSecondary,
            modifier = Modifier.glass(CircleShape, Palette.glassPill).clickable(onClick = onSettings).padding(horizontal = 10.dp, vertical = 8.dp),
        )
    }
}

@Composable
private fun EmptyDetail(text: String? = null) {
    // 光晕按整扇窗口定位，这里补上底，右栏才不会是黑的
    Box(Modifier.fillMaxSize()) {
        GlowBackdrop()
        if (text != null) EmptyState(text, Modifier.align(Alignment.Center))
    }
}
