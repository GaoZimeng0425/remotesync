package dev.local.remotesync.ui

import dev.chrisbanes.haze.HazeTint
import androidx.compose.foundation.IndicationNodeFactory
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.interaction.InteractionSource
import androidx.compose.foundation.interaction.PressInteraction
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LocalRippleConfiguration
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.node.DelegatableNode
import androidx.compose.ui.node.DrawModifierNode
import androidx.compose.ui.node.invalidateDraw
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/** SPEC §5.2 的 Android 色板。只有深色一套，不跟随系统的浅色外观，也不取壁纸色 */
object Palette {
    val background = Color(0xFF000000)
    val glowIndigo = Color(0xFF4A5BFF)
    val glowCyan = Color(0xFF27D3FF)
    val textPrimary = Color(0xFFF5F5F7)
    val textSecondary = Color(0xFFA1A1A6)
    val textTertiary = Color(0xFF6E6E73)
    val light = Color(0xFFF4F4F5)
    val onLight = Color(0xFF000000)
    /** 浅色玻璃上的次要信息，例如自己发出的那条气泡里的时间 */
    val onLightSecondary = Color(0x8C000000)
    /** 选中的设备行把高光换成这一圈，比高光亮 */
    val selectedHighlight: Brush = SolidColor(Color(0x8CFFFFFF))
    val ok = Color(0xFF4ADE80)
    val error = Color(0xFFF87171)
    val pressOverlay = Color(0x14FFFFFF)
    val progressTrackOnLight = Color(0x1F000000)
    val progressFillOnLight = Color(0xD9000000)

    // 玻璃的底。要叠几种颜色时按顺序画，排在前面的在下面
    val glassCard = listOf(Color(0x12FFFFFF))
    val glassSent = listOf(Color(0xE6FFFFFF))
    val glassReceived = listOf(Color(0x59000000), Color(0x0FFFFFFF))
    /** 确认框开在自己的窗口里，背后没有模糊可借，底要够实，浅色的气泡才透不上来 */
    val glassDialog = listOf(Color(0xE6000000), Color(0x0FFFFFFF))
    val glassPill = listOf(Color(0x14FFFFFF))
    val glassBar = listOf(Color(0x73000000), Color(0x0FFFFFFF))

    /** 磨砂玻璃条模糊底下内容时再叠的颜色，和 glassBar 对应 */
    val frostedTints = listOf(HazeTint(Color(0x73000000)), HazeTint(Color(0x0FFFFFFF)))

    /** 玻璃的高光：一道自上而下由亮转暗的描边。斜着走的话，很宽的输入框顶边会两头亮、中间暗 */
    val glassHighlight = Brush.verticalGradient(0f to Color(0x59FFFFFF), 1f to Color(0x1FFFFFFF))

    private val identity = listOf(
        Color(0xFF2E6E7E),
        Color(0xFF3D5A99),
        Color(0xFF3E7D4E),
        Color(0xFF8C5A2E),
        Color(0xFF8C4A6B),
        Color(0xFF6B4A8C),
        Color(0xFF994A44),
        Color(0xFF6E7A2E),
    )

    /** 头像的身份色：同名同色，换设备也不变 */
    fun identityColor(name: String): Color = identity[name.sumOf { it.code } % identity.size]
}

/** SPEC §5.3 的 Android 字阶。同时映射成 Material 的角色，Material 组件内部的文字跟着走 */
object Type {
    val screenTitle = TextStyle(fontWeight = FontWeight.SemiBold, fontSize = 19.sp, lineHeight = 24.sp)
    val dialogTitle = TextStyle(fontWeight = FontWeight.SemiBold, fontSize = 16.sp, lineHeight = 22.sp)
    val chatTitle = TextStyle(fontWeight = FontWeight.SemiBold, fontSize = 13.5.sp, lineHeight = 18.sp)
    val rowTitle = TextStyle(fontWeight = FontWeight.Medium, fontSize = 14.5.sp, lineHeight = 20.sp)
    val body = TextStyle(fontSize = 16.sp, lineHeight = 23.sp)
    val note = TextStyle(fontSize = 13.sp, lineHeight = 18.sp)
    val caption = TextStyle(fontSize = 12.sp, lineHeight = 16.sp)
    val sectionHeader = TextStyle(fontSize = 11.5.sp, lineHeight = 16.sp)
    val micro = TextStyle(fontSize = 11.sp, lineHeight = 14.sp)
    val input = TextStyle(fontSize = 14.sp, lineHeight = 21.sp)
    val avatarText = TextStyle(fontWeight = FontWeight.SemiBold, fontSize = 15.sp, lineHeight = 18.sp)
    val primaryButton = TextStyle(fontWeight = FontWeight.SemiBold, fontSize = 15.sp, lineHeight = 18.sp)
    val secondaryButton = TextStyle(fontWeight = FontWeight.SemiBold, fontSize = 14.sp, lineHeight = 18.sp)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RemoteSyncTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = darkColorScheme(
            // 主按钮和实心控件是浅底黑色，没有大面积的强调色，所以 primary 是浅色
            primary = Palette.textPrimary,
            onPrimary = Palette.onLight,
            background = Palette.background,
            onBackground = Palette.textPrimary,
            surface = Palette.background,
            onSurface = Palette.textPrimary,
            onSurfaceVariant = Palette.textSecondary,
            outline = Palette.textTertiary,
            error = Palette.error,
        ),
        typography = Typography(
            headlineSmall = Type.dialogTitle,
            titleLarge = Type.screenTitle,
            titleMedium = Type.rowTitle,
            titleSmall = Type.chatTitle,
            bodyLarge = Type.body,
            bodyMedium = Type.note,
            bodySmall = Type.caption,
            labelLarge = Type.input,
            labelMedium = Type.caption,
            labelSmall = Type.micro,
        ),
    ) {
        // 必须盖在 MaterialTheme 里面：它自带的按压反馈有波纹和雪花噪点，纯黑底上很显眼
        CompositionLocalProvider(
            LocalIndication provides FlatPressIndication,
            LocalRippleConfiguration provides null,
            content = content,
        )
    }
}

/** 按下就叠一层均匀的半透明白，松手即消，没有扩散动画 */
private object FlatPressIndication : IndicationNodeFactory {
    override fun create(interactionSource: InteractionSource): DelegatableNode = FlatPressNode(interactionSource)

    override fun equals(other: Any?): Boolean = other === this

    override fun hashCode(): Int = System.identityHashCode(this)
}

private class FlatPressNode(
    private val interactionSource: InteractionSource,
) : Modifier.Node(), DrawModifierNode {
    private var pressed = false

    override fun onAttach() {
        pressed = false
        coroutineScope.launch {
            var pressCount = 0
            interactionSource.interactions.collect { interaction ->
                when (interaction) {
                    is PressInteraction.Press -> pressCount++
                    is PressInteraction.Release, is PressInteraction.Cancel ->
                        pressCount = (pressCount - 1).coerceAtLeast(0)
                }
                val nowPressed = pressCount > 0
                if (pressed != nowPressed) {
                    pressed = nowPressed
                    invalidateDraw()
                }
            }
        }
    }

    override fun onDetach() {
        pressed = false
    }

    override fun ContentDrawScope.draw() {
        drawContent()
        if (pressed) {
            drawRect(color = Palette.pressOverlay)
        }
    }
}

/** SPEC §5.4 的 Android 间距与形状 */
object Metrics {
    val chatPadding: Dp = 12.dp
    val twoPaneMinWidth: Dp = 720.dp
    val daySeparatorSpacing: Dp = 16.dp

    val bubblePadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp)
    val bubbleShape = RoundedCornerShape(20.dp)
    val fileBubbleMaxWidth = 360.dp
    /** 发送中状态文字那一格的最小宽度：速度一跳文字长短就变，格子不跟着变，气泡才不抖 */
    val transferLineMinWidth = 200.dp
    val thumbnailSize = 44.dp
    val thumbnailShape = RoundedCornerShape(8.dp)
    /** 待发送附件那一格最前面的图标。图片解得出来时换成同样大的缩略图，这一格的高矮才不变 */
    val attachmentIconSize = 16.dp
    val attachmentThumbShape = RoundedCornerShape(4.dp)

    val avatarSize: Dp = 36.dp
    val avatarShape = RoundedCornerShape(12.dp)
    val rowCardShape = RoundedCornerShape(16.dp)
    val rowCardOuter = PaddingValues(horizontal = 16.dp, vertical = 4.dp)
    val rowCardInner = PaddingValues(horizontal = 12.dp, vertical = 10.dp)

    val primaryButtonHeight: Dp = 48.dp
    val primaryButtonShape = RoundedCornerShape(16.dp)
    val secondaryButtonHeight: Dp = 44.dp
    val fieldShape = RoundedCornerShape(16.dp)
    val dialogShape = RoundedCornerShape(20.dp)

    /** 操作清单里的每一行 */
    val actionRowShape = RoundedCornerShape(12.dp)
    val actionRowInner = PaddingValues(horizontal = 8.dp, vertical = 10.dp)
    val actionIconSize: Dp = 20.dp
    val actionLabelGap: Dp = 14.dp

    /** 输入容器：附件、输入框、发送键嵌在同一个胶囊里 */
    val composerShape = RoundedCornerShape(24.dp)
    /** 磨砂玻璃条的模糊半径 */
    val frostedBlur: Dp = 24.dp
    val composerKeySize: Dp = 38.dp
    val smallIconSize: Dp = 24.dp

    /** 文字气泡里，状态加时间加复制键（发出的）或时间加复制键（收到的）占的那一条宽度 */
    val metaSlotSent: Dp = 76.dp
    val metaSlotReceived: Dp = 60.dp
    val bubbleMetaIcon: Dp = 14.dp
}

object TimeText {
    private val clock = DateTimeFormatter.ofPattern("HH:mm")
    private val monthDay = DateTimeFormatter.ofPattern("M月d日")
    private val fullDate = DateTimeFormatter.ofPattern("yyyy年M月d日")

    private fun dateOf(millis: Long): LocalDate = Instant.ofEpochMilli(millis).atZone(ZoneId.systemDefault()).toLocalDate()

    fun stamp(millis: Long): String =
        Instant.ofEpochMilli(millis).atZone(ZoneId.systemDefault()).toLocalTime().format(clock)

    fun daySeparator(millis: Long, today: LocalDate = LocalDate.now()): String {
        val date = dateOf(millis)
        return when (date) {
            today -> "今天"
            today.minusDays(1) -> "昨天"
            else -> if (date.year == today.year) date.format(monthDay) else date.format(fullDate)
        }
    }

    fun sameDay(first: Long, second: Long): Boolean = dateOf(first) == dateOf(second)

    /** 设备列表里的时间：今天写时刻，昨天写「昨天」，和会话里的日期分隔线同一个口径 */
    fun listStamp(millis: Long, today: LocalDate = LocalDate.now()): String {
        val date = dateOf(millis)
        return when {
            date == today -> stamp(millis)
            date == today.minusDays(1) -> "昨天"
            date.year == today.year -> date.format(monthDay)
            else -> date.format(fullDate)
        }
    }
}
