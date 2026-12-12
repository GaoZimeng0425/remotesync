package dev.local.remotesync.ui

import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.os.Build
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.hazeEffect
import dev.chrisbanes.haze.hazeSource
import dev.chrisbanes.haze.rememberHazeState
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * 标准件（SPEC §5.5）。各处只组装，不另写同形态的件。
 * 可点的件都把 clip 写在 background 和 clickable 之前，按压反馈才裁得进圆角。
 */

// —— 玻璃 ——

/** 玻璃的底：把几层半透明的颜色依次盖上去，排在前面的在下面 */
fun Modifier.glassFill(layers: List<Color> = Palette.glassCard): Modifier {
    var filled = this
    layers.forEach { filled = filled.background(it) }
    return filled
}

/** 玻璃：裁形、透底的几层颜色、一道左上亮右下暗的细高光。背后只有光晕，不做模糊，靠透出光晕显出层次 */
fun Modifier.glass(shape: Shape, layers: List<Color> = Palette.glassCard): Modifier =
    clip(shape).glassFill(layers).border(1.dp, Palette.glassHighlight, shape)

/** 玻璃胶囊材质。后面接 clickable 时按压反馈裁进胶囊 */
fun Modifier.pillGlass(): Modifier = glass(CircleShape, Palette.glassPill)

/**
 * 磨砂玻璃：模糊它下面滚过的内容。真的模糊要 Android 12，更早的系统上只剩半透明的底。
 * 调用方把它挂在 [GlassScreen] 给的顶栏或底栏上，底下模糊的是整页的光晕和内容。
 * 整条通栏的不描高光，描了四边会像两道分割线；浮在内容上的胶囊才描。
 */
fun Modifier.frosted(state: HazeState, shape: Shape = RectangleShape, highlight: Boolean = false): Modifier =
    clip(shape)
        .then(
            if (Build.VERSION.SDK_INT >= 31) {
                Modifier.hazeEffect(
                    state,
                    HazeStyle(
                        backgroundColor = Palette.background,
                        tints = Palette.frostedTints,
                        blurRadius = Metrics.frostedBlur,
                        noiseFactor = 0f,
                    ),
                )
            } else {
                Modifier.glassFill(Palette.glassBar)
            },
        )
        .then(if (highlight) Modifier.border(1.dp, Palette.glassHighlight, shape) else Modifier)

/**
 * 页面底：纯黑上两团很淡的冷色光晕，靛蓝偏窗口左上，青在窗口右下。不动。
 * 按整扇窗口定位，双栏时左右两格各画自己那一块，拼起来是连续的一团。
 */
@Composable
fun GlowBackdrop(modifier: Modifier = Modifier) {
    var origin by remember { mutableStateOf(Offset.Zero) }
    val window = LocalWindowInfo.current.containerSize
    Canvas(
        modifier
            .fillMaxSize()
            .clipToBounds()
            .onGloballyPositioned { origin = it.positionInRoot() },
    ) {
        drawRect(Palette.background)
        translate(-origin.x, -origin.y) {
            val w = window.width.toFloat().coerceAtLeast(1f)
            val h = window.height.toFloat().coerceAtLeast(1f)
            // 靛蓝的中心放在窗口左上到中间之间：双栏时它会漫进右边那一栏，深色的玻璃才有东西可透
            glow(Palette.glowIndigo, 0.22f, Offset(w * 0.28f, -h * 0.08f), w * 0.85f)
            glow(Palette.glowCyan, 0.14f, Offset(w * 1.0f, h * 1.05f), w * 0.70f)
        }
    }
}

private fun DrawScope.glow(color: Color, alpha: Float, center: Offset, radius: Float) {
    drawCircle(
        brush = Brush.radialGradient(colors = listOf(color.copy(alpha = alpha), Color.Transparent), center = center, radius = radius),
        radius = radius,
        center = center,
    )
}

/**
 * 一页的壳。底色和光晕铺满，内容也铺满整页；顶栏和底栏浮在上面，内容从它们下面滚过。
 * 玻璃要背后有内容才像玻璃，所以光晕和内容画在同一层里，顶栏和底栏用 [frosted] 模糊的就是它们。
 * 顶栏和底栏多高，内容上下就让出多少，由 [content] 收到的内边距给出。
 */
@Composable
fun GlassScreen(
    modifier: Modifier = Modifier,
    topBar: @Composable (HazeState) -> Unit,
    bottomBar: (@Composable (HazeState) -> Unit)? = null,
    content: @Composable (PaddingValues) -> Unit,
) {
    val haze = rememberHazeState()
    var topHeight by remember { mutableIntStateOf(0) }
    var bottomHeight by remember { mutableIntStateOf(0) }
    val density = LocalDensity.current
    val padding = PaddingValues(
        top = with(density) { topHeight.toDp() },
        bottom = with(density) { bottomHeight.toDp() },
    )
    Box(modifier.fillMaxSize()) {
        Box(Modifier.fillMaxSize().hazeSource(haze)) {
            GlowBackdrop()
            content(padding)
        }
        Box(Modifier.align(Alignment.TopStart).onSizeChanged { topHeight = it.height }) { topBar(haze) }
        if (bottomBar != null) {
            Box(Modifier.align(Alignment.BottomStart).onSizeChanged { bottomHeight = it.height }) { bottomBar(haze) }
        }
    }
}

// —— 其余标准件 ——

/** 身份色头像：底色按名字取，里面是名字的第一个字 */
@Composable
fun Avatar(name: String, modifier: Modifier = Modifier) {
    Box(
        modifier.size(Metrics.avatarSize).background(Palette.identityColor(name), Metrics.avatarShape),
        contentAlignment = Alignment.Center,
    ) {
        Text(name.take(1).uppercase().ifBlank { "·" }, style = Type.avatarText, color = Palette.textPrimary, maxLines = 1)
    }
}

/** 设备行的卡片壳，一张玻璃。选中的行把高光换成更亮的一圈描边 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun RowCard(
    selected: Boolean,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
    modifier: Modifier = Modifier,
    content: @Composable RowScope.() -> Unit,
) {
    Row(
        modifier
            .padding(Metrics.rowCardOuter)
            .fillMaxWidth()
            .clip(Metrics.rowCardShape)
            .glassFill(Palette.glassCard)
            .border(1.dp, if (selected) Palette.selectedHighlight else Palette.glassHighlight, Metrics.rowCardShape)
            .combinedClickable(onClickLabel = "打开会话", onLongClickLabel = "设备操作", onClick = onClick, onLongClick = onLongClick)
            .padding(Metrics.rowCardInner),
        verticalAlignment = Alignment.CenterVertically,
        content = content,
    )
}

/** 整页的标题。有返回键时左边收紧，右边可以放操作 */
@Composable
fun ScreenHeader(
    title: String,
    modifier: Modifier = Modifier,
    onBack: (() -> Unit)? = null,
    actions: @Composable RowScope.() -> Unit = {},
) {
    Row(
        modifier.fillMaxWidth().statusBarsPadding().padding(horizontal = 6.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        BackButton(onBack)
        Text(
            title,
            style = Type.screenTitle,
            color = Palette.textPrimary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f).padding(start = if (onBack != null) 6.dp else 14.dp),
        )
        actions()
    }
}

/** 会话页的头部：返回键（双栏不显示）、标题、下面一行地址 */
@Composable
fun ChatHeader(title: String, subtitle: String, onBack: (() -> Unit)?, modifier: Modifier = Modifier) {
    Row(
        modifier.fillMaxWidth().statusBarsPadding().padding(horizontal = 6.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        BackButton(onBack)
        Column(Modifier.weight(1f).padding(start = 6.dp, top = 6.dp, bottom = 6.dp)) {
            Text(title, style = Type.chatTitle, color = Palette.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(
                subtitle,
                style = Type.caption,
                color = Palette.textSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = 2.dp),
            )
        }
    }
}

@Composable
private fun BackButton(onBack: (() -> Unit)?) {
    if (onBack != null) {
        IconButton(onClick = onBack) {
            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回", tint = Palette.textSecondary)
        }
    }
}

/** 分组小标题。它自带的上距叠在调用方的间距上，组与组之间才分得开 */
@Composable
fun SectionHeader(text: String, modifier: Modifier = Modifier) {
    Text(text, style = Type.sectionHeader, color = Palette.textTertiary, modifier = modifier.padding(top = 8.dp))
}

/** 主按钮：浅底黑字，保持不透明，暗色的玻璃做主按钮看不清。禁用时换成玻璃的底色，字变灰 */
@Composable
fun PrimaryButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    leading: @Composable RowScope.(Color) -> Unit = { _ -> },
) {
    val tint = if (enabled) Palette.onLight else Palette.textTertiary
    Row(
        modifier
            .height(Metrics.primaryButtonHeight)
            .clip(Metrics.primaryButtonShape)
            .background(if (enabled) Palette.light else Palette.glassPill.first())
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        leading(tint)
        Text(text, style = Type.primaryButton, color = tint, maxLines = 1)
    }
}

/** 次按钮：玻璃胶囊。danger 时字是失败色，用在删东西、作废凭据这类操作上 */
@Composable
fun GlassButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    danger: Boolean = false,
) {
    Box(
        modifier
            .height(Metrics.secondaryButtonHeight)
            .pillGlass()
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 18.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text,
            style = Type.secondaryButton,
            color = when {
                !enabled -> Palette.textTertiary
                danger -> Palette.error
                else -> Palette.textPrimary
            },
            maxLines = 1,
        )
    }
}

/** 带标题的输入框：玻璃的底，没有描边 */
@Composable
fun LabeledField(
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    placeholder: String = "",
    keyboardType: KeyboardType = KeyboardType.Unspecified,
    enabled: Boolean = true,
) {
    Column(modifier) {
        Text(label, style = Type.caption, color = Palette.textSecondary)
        Spacer(Modifier.height(6.dp))
        TextField(
            value = value,
            onValueChange = onValueChange,
            modifier = Modifier.fillMaxWidth(),
            textStyle = Type.input.copy(color = Palette.textPrimary),
            placeholder = { Text(placeholder, style = Type.input, color = Palette.textTertiary, maxLines = 1) },
            singleLine = true,
            enabled = enabled,
            keyboardOptions = KeyboardOptions(keyboardType = keyboardType),
            colors = TextFieldDefaults.colors(
                focusedContainerColor = Palette.glassCard.first(),
                unfocusedContainerColor = Palette.glassCard.first(),
                disabledContainerColor = Palette.glassCard.first(),
                focusedIndicatorColor = Color.Transparent,
                unfocusedIndicatorColor = Color.Transparent,
                disabledIndicatorColor = Color.Transparent,
                cursorColor = Palette.textPrimary,
            ),
            shape = Metrics.fieldShape,
        )
    }
}

/** 可点复制的行：一张玻璃，点整行就把 copy 放进剪贴板，右边一枚复制图标 */
@Composable
fun CopyRow(value: String, modifier: Modifier = Modifier, copy: String = value, hint: String? = null) {
    val copyText = rememberTextCopier()
    Row(
        modifier
            .fillMaxWidth()
            .glass(Metrics.rowCardShape)
            .clickable(onClickLabel = "拷贝") { copyText(copy) }
            .padding(start = 14.dp, top = 10.dp, end = 8.dp, bottom = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(value, style = Type.note, color = Palette.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (hint != null) {
                Text(hint, style = Type.caption, color = Palette.textSecondary, modifier = Modifier.padding(top = 2.dp))
            }
        }
        Icon(
            Icons.Outlined.ContentCopy,
            contentDescription = null,
            tint = Palette.textSecondary,
            modifier = Modifier.padding(horizontal = 10.dp).size(18.dp),
        )
    }
}

/** 开关行：左边标题和一行说明，右边系统的开关，整行是一个开关，点哪里都是拨。用在设置页里只有开和关两种状态的选项 */
@Composable
fun SwitchRow(
    title: String,
    caption: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    // 拨动的语义放在整行上，读屏软件把标题、说明和开关状态当一项念；开关自己不再接点击，免得一次点两下
    Row(
        modifier
            .fillMaxWidth()
            .glass(Metrics.rowCardShape)
            .toggleable(value = checked, role = Role.Switch, onValueChange = onCheckedChange)
            .padding(Metrics.rowCardInner),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, style = Type.body, color = Palette.textPrimary)
            Text(caption, style = Type.caption, color = Palette.textSecondary, modifier = Modifier.padding(top = 2.dp))
        }
        Switch(checked = checked, onCheckedChange = null)
    }
}

/** 二选一行（SPEC §5.5）：标题和说明在上面，下面并排两个玻璃胶囊，各是一个选项。点哪个选哪个，整行瞬变 */
@Composable
fun <T> ChoiceRow(
    title: String,
    caption: String,
    options: List<Pair<T, String>>,
    selected: T,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier
            .fillMaxWidth()
            .glass(Metrics.rowCardShape)
            .padding(Metrics.rowCardInner),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Column {
            Text(title, style = Type.body, color = Palette.textPrimary)
            Text(caption, style = Type.caption, color = Palette.textSecondary, modifier = Modifier.padding(top = 2.dp))
        }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            options.forEach { (value, label) ->
                val isSelected = value == selected
                Box(
                    Modifier
                        .weight(1f)
                        .height(Metrics.secondaryButtonHeight)
                        .then(
                            if (isSelected) {
                                Modifier.clip(CircleShape).glassFill(Palette.glassPill)
                                    .border(1.dp, Palette.selectedHighlight, CircleShape)
                            } else {
                                Modifier.pillGlass()
                            },
                        )
                        // 胶囊自己是一个单选项，读屏念的是这一行的标题加选项的名字
                        .semantics { contentDescription = "$title，$label" }
                        .selectable(selected = isSelected, role = Role.RadioButton, onClick = { onSelect(value) })
                        .padding(horizontal = 14.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        label,
                        style = Type.secondaryButton,
                        color = if (isSelected) Palette.textPrimary else Palette.textSecondary,
                        maxLines = 1,
                        // 选项的名字已经在胶囊的 contentDescription 里，文字不再单独进读屏，免得念两遍
                        modifier = Modifier.clearAndSetSemantics {},
                    )
                }
            }
        }
    }
}

/** 状态点加文案。点的颜色由调用方按状态给 */
@Composable
fun DotLabel(color: Color, text: String, modifier: Modifier = Modifier) {
    Row(modifier, verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(7.dp).background(color, CircleShape))
        Text(text, style = Type.note, color = Palette.textPrimary, modifier = Modifier.padding(start = 10.dp))
    }
}

/** 小图标键。默认占位 24，气泡里时间旁边的那一枚只要 16。Compose 的可点件自带 48 的最小触达区，只扩触达不占版式 */
@Composable
fun SmallIconButton(
    icon: ImageVector,
    contentDescription: String?,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    boxSize: Dp = Metrics.smallIconSize,
    iconSize: Dp = 16.dp,
    tint: Color = Palette.textSecondary,
) {
    Box(
        modifier
            .size(boxSize)
            .clip(CircleShape)
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, contentDescription, tint = tint, modifier = Modifier.size(iconSize))
    }
}

/** 居中的确认框：一张玻璃，标题、正文、底部等宽的两个键 */
@Composable
fun ConfirmDialog(
    title: String,
    text: String,
    confirmText: String,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
    confirmDanger: Boolean = false,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        modifier = Modifier.glass(Metrics.dialogShape, Palette.glassDialog),
        title = { Text(title, style = Type.dialogTitle, color = Palette.textPrimary) },
        text = { Text(text, style = Type.note, color = Palette.textSecondary) },
        confirmButton = {
            Row(Modifier.fillMaxWidth().padding(top = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                GlassButton("取消", onDismiss, Modifier.weight(1f))
                if (confirmDanger) {
                    GlassButton(confirmText, onConfirm, Modifier.weight(1f), danger = true)
                } else {
                    PrimaryButton(confirmText, onConfirm, Modifier.weight(1f))
                }
            }
        },
        shape = Metrics.dialogShape,
        containerColor = Color.Transparent,
    )
}

/** 带一个输入框的提示框：一张玻璃，标题、带标题的输入框、底部等宽的两个键（SPEC §5.5） */
@Composable
fun InputDialog(
    title: String,
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
    confirmText: String,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        modifier = Modifier.glass(Metrics.dialogShape, Palette.glassDialog),
        title = { Text(title, style = Type.dialogTitle, color = Palette.textPrimary) },
        text = { LabeledField(label, value, onValueChange) },
        confirmButton = {
            Row(Modifier.fillMaxWidth().padding(top = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                GlassButton("取消", onDismiss, Modifier.weight(1f))
                PrimaryButton(confirmText, onConfirm, Modifier.weight(1f))
            }
        },
        shape = Metrics.dialogShape,
        containerColor = Color.Transparent,
    )
}

/** 居中的提示框：和确认框同一张玻璃，只说一件事，底部只有一个键 */
@Composable
fun NoticeDialog(title: String, text: String, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        modifier = Modifier.glass(Metrics.dialogShape, Palette.glassDialog),
        title = { Text(title, style = Type.dialogTitle, color = Palette.textPrimary) },
        text = { Text(text, style = Type.note, color = Palette.textSecondary) },
        confirmButton = {
            Row(Modifier.fillMaxWidth().padding(top = 16.dp)) {
                PrimaryButton("好", onDismiss, Modifier.weight(1f))
            }
        },
        shape = Metrics.dialogShape,
        containerColor = Color.Transparent,
    )
}

/** 解码用的调度器，生产里在 IO 上。测试里换成主线程上的，用例里就不起真的后台线程 */
internal val LocalDecodeDispatcher = staticCompositionLocalOf<CoroutineDispatcher> { Dispatchers.IO }

/** 看大图：盖住整个屏幕的黑底，图片按屏幕等比放大到放得下为止。点一下或者按返回键关掉（SPEC §5.5） */
@Composable
fun ImageViewerDialog(path: String, onDismiss: () -> Unit) {
    // 解出的图要放得下整扇窗口，取窗口短边的像素数做采样下限
    val window = LocalWindowInfo.current.containerSize
    val edge = remember(window) { minOf(window.width, window.height) }
    val decode = LocalDecodeDispatcher.current
    var bitmap by remember(path) { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(path) {
        val decoded = withContext(decode) { decodeSampled(path, edge) }?.asImageBitmap()
        // 钉回主线程再画；Robolectric 的调度器不切线程，IO 上回来会直接在 IO 线程写状态
        withContext(Dispatchers.Main.immediate) {
            // 图坏了就关掉，别让人卡在一层黑上
            if (decoded == null) onDismiss() else bitmap = decoded
        }
    }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(
            Modifier
                .fillMaxSize()
                .background(Color.Black)
                .clickable(onClickLabel = "关闭", onClick = onDismiss),
            contentAlignment = Alignment.Center,
        ) {
            bitmap?.let {
                Image(it, contentDescription = File(path).name, modifier = Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
            }
        }
    }
}

/** 降采样解码，采样倍数是 2 的幂，两边都还够 [edge] 大才再降一半。用 ImageDecoder 不用 BitmapFactory：只有它按照片自带的方向转正，相机拍的竖图才不是横的（SPEC §5.5） */
internal fun decodeSampled(path: String, edge: Int): Bitmap? = runCatching {
    val source = ImageDecoder.createSource(File(path))
    ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
        var sample = 1
        while (info.size.width / (sample * 2) >= edge && info.size.height / (sample * 2) >= edge) sample *= 2
        decoder.setTargetSampleSize(sample)
        // 和原来 BitmapFactory 给的一样是软件位图
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
    }
}.getOrNull()

/** 操作清单里的一行 */
class Action(val label: String, val icon: ImageVector, val run: () -> Unit)

/** 操作清单：和确认框同一张玻璃，标题下面每行是一个操作，点一行就做这件事并关掉清单，底部只有「取消」 */
@Composable
fun ActionListDialog(title: String, actions: List<Action>, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        modifier = Modifier.glass(Metrics.dialogShape, Palette.glassDialog),
        title = { Text(title, style = Type.dialogTitle, color = Palette.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis) },
        text = {
            Column {
                for (action in actions) {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .clip(Metrics.actionRowShape)
                            .clickable {
                                onDismiss()
                                action.run()
                            }
                            .padding(Metrics.actionRowInner),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(action.icon, contentDescription = null, tint = Palette.textSecondary, modifier = Modifier.size(Metrics.actionIconSize))
                        Text(action.label, style = Type.rowTitle, color = Palette.textPrimary, modifier = Modifier.padding(start = Metrics.actionLabelGap))
                    }
                }
            }
        },
        confirmButton = {
            Row(Modifier.fillMaxWidth().padding(top = 16.dp)) {
                GlassButton("取消", onDismiss, Modifier.weight(1f))
            }
        },
        shape = Metrics.dialogShape,
        containerColor = Color.Transparent,
    )
}

/** 空态：居中的一行说明。带 detail 时它升成标题，说明放在下面；可以带一个操作 */
@Composable
fun EmptyState(text: String, modifier: Modifier = Modifier, detail: String? = null, action: (@Composable () -> Unit)? = null) {
    Column(
        modifier.fillMaxSize().padding(horizontal = 32.dp, vertical = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        if (detail == null) {
            Text(text, style = Type.note, color = Palette.textSecondary, textAlign = TextAlign.Center)
        } else {
            Text(text, style = Type.rowTitle, color = Palette.textPrimary, textAlign = TextAlign.Center)
            Text(
                detail,
                style = Type.note,
                color = Palette.textSecondary,
                textAlign = TextAlign.Center,
                modifier = Modifier.padding(top = 6.dp),
            )
        }
        action?.let { Box(Modifier.heightIn(min = Metrics.secondaryButtonHeight).padding(top = 16.dp)) { it() } }
    }
}
