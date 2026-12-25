package app.shiye.mobile.sunset

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.Typography
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.intl.Locale
import androidx.compose.ui.text.intl.LocaleList
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextIndent
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import app.shiye.mobile.Kind
import app.shiye.mobile.R
import app.shiye.mobile.ShiyeTheme

/** 朱日落山的颜色。山外是纸面，山里（页库、搜索、索问）用 [Inside]。 */
internal data class Tones(
    val dark: Boolean,
    val skyTop: Color, val skyLow: Color,
    val ink: Color, val quiet: Color, val hint: Color,
    /** 要你留意的事：时间到了、没存成。 */
    val rust: Color,
    val far: Color, val mid: Color, val near: Color, val nearLow: Color, val onNear: Color,
    val sun: Color, val sunHigh: Color, val glow: Color, val onSun: Color,
    /** 实色按钮和可点的文字。 */
    val act: Color, val onAct: Color,
    /** 四边一致的浅底卡片。 */
    val soft: Color,
    val good: Color, val fair: Color,
    val accentOnNear: Color = Color(0xFFF6B493),
    val offline: Color = rust,
    val editCursor: Color = Color(0xFFDA532B),
    val inactiveOnNear: Color = Color(0xFF37554B),
    val goodOnPaper: Color = good,
    /** 首页近山上的输入纸条与展开后的写字卡（日间浅纸、夜间柔和深青灰，确保占位字对比 ≥ 4.5:1 且不刺眼）。 */
    val slipBg: Color = Color(0xFFF6F9F6),
    val slipHint: Color = Color(0xFF4A5E54),
    val slipIcon: Color = Color(0xFF2F5D50),
    val slipInk: Color = ink,
    val writeCardBg: Color = Color.White,
    val writeCardStroke: Color = Color(0xFFC3D5CB),
    val timeText: Color = Color(0xFF3F544A),
    /** 底行矮山上的圆钮底色（找和问）。 */
    val hillButton: Color = Color(0xFF2F6153),
    /** 类型色（50/51 降饱和矿物色）：列表图标与顶部选中下划线共用。 */
    val kindAll: Color = Color(0xFFDA532B),
    val kindArticle: Color = Color(0xFF3B7196),
    val kindIdea: Color = Color(0xFFA87820),
    val kindTask: Color = Color(0xFF267857),
    val kindNote: Color = Color(0xFF7E568F),
    /** 列表行提要文字色（未读 / 常规）。 */
    val excerpt: Color = Color(0xFF455A50),
    /** 第 50—51 页列表降噪专用色阶。 */
    val divider: Color = Color(0xFFDDE6E0),
    val readInk: Color = Color(0xFF4F635A),
    val readExcerpt: Color = Color(0xFF5A6F65),
    val readIcon: Color = Color(0xFF6B8A9C),
    val metaDot: Color = Color(0xFF9EB0A6),
    val meterGood: Color = Color(0xFF367C61),
    val meterFair: Color = Color(0xFFB89352),
    val meterWarn: Color = Color(0xFFC25232),
    val meterMuted: Color = Color(0xFFBCCAC2),
    val chipBg: Color = Color(0xFFE5EDE7),
    val chipInk: Color = Color(0xFF284D3D),
    /** 「主动思考」打开时的底色，比普通胶囊深一档。 */
    val thinkOn: Color = Color(0xFFD3E6DB),
    val thumbBg: Color = Color(0xFFE2EAE5),
    val thumbStroke: Color = Color(0xFFCBD8D0),
    val undatedTaskRing: Color = Color(0xFF6E8A7E),
    val doneTaskFill: Color = Color(0xFF5D9179),
) {
    fun kindColor(kind: Kind): Color = when (kind) {
        Kind.article -> kindArticle
        Kind.idea -> kindIdea
        Kind.task -> kindTask
        Kind.note -> kindNote
    }

    fun tabColor(tab: LibraryTab): Color = when (tab) {
        LibraryTab.All -> kindAll
        LibraryTab.Article -> kindArticle
        LibraryTab.Idea -> kindIdea
        LibraryTab.Task -> kindTask
        LibraryTab.Note -> kindNote
    }
}

internal val Day = Tones(
    dark = false,
    skyTop = Color(0xFFF3F7F3), skyLow = Color(0xFFE4EDE7),
    ink = Color(0xFF14261F), quiet = Color(0xFF556A60), hint = Color(0xFF4A5E54), rust = Color(0xFFB83F1C),
    far = Color(0xFFB7D0C4), mid = Color(0xFF7BA594), near = Color(0xFF1A4B3F), nearLow = Color(0xFF123A31), onNear = Color(0xFFEAF3EE),
    sun = Color(0xFFDA532B), sunHigh = Color(0xFFEE7B4B), glow = Color(0xFFF2986F), onSun = Color.White,
    act = Color(0xFF143E35), onAct = Color.White, soft = Color(0xFFE3EEE7),
    good = Color(0xFF2B7257), fair = Color(0xFF8A5A12), goodOnPaper = Color(0xFF2F7A5F)
)

internal val Night = Tones(
    dark = true,
    skyTop = Color(0xFF0E1917), skyLow = Color(0xFF16302A),
    ink = Color(0xFFE8EFEA), quiet = Color(0xFF9DB1A8), hint = Color(0xFF8CA198), rust = Color(0xFFF29A78),
    far = Color(0xFF2C4F46), mid = Color(0xFF21433A), near = Color(0xFF0B2620), nearLow = Color(0xFF081C18), onNear = Color(0xFFD5E2DB),
    sun = Color(0xFFF1D3AE), sunHigh = Color(0xFFF8E4C9), glow = Color(0xFFE8C79A), onSun = Color(0xFF3A2A18),
    act = Color(0xFFCFE3D9), onAct = Color(0xFF0E1917), soft = Color(0xFF1A2B27),
    good = Color(0xFF8FC7AE), fair = Color(0xFFE5B870),
    offline = Color(0xFFF0B48E), editCursor = Color(0xFFEB6F49), inactiveOnNear = Color(0xFF30483F),
    slipBg = Color(0xFF223B34), slipHint = Color(0xFFC2D6CC), slipIcon = Color(0xFF98BEB0), slipInk = Color(0xFFEDF4F0),
    writeCardBg = Color(0xFF172924), writeCardStroke = Color(0xFF2E4940), timeText = Color(0xFF9DB1A8),
    hillButton = Color(0xFF223B34),
    kindAll = Color(0xFFEE7B4B),
    kindArticle = Color(0xFF7FAFD0),
    kindIdea = Color(0xFFD9B462),
    kindTask = Color(0xFF72C29B),
    kindNote = Color(0xFFC19ED4),
    excerpt = Color(0xFFA2B6AC),
    divider = Color(0xFF1C2B25),
    readInk = Color(0xFFB8C8C0),
    readExcerpt = Color(0xFF8A9E94),
    readIcon = Color(0xFF56768B),
    metaDot = Color(0xFF536B61),
    meterGood = Color(0xFF4E8C72),
    meterFair = Color(0xFFB5935A),
    meterWarn = Color(0xFFD87D62),
    meterMuted = Color(0xFF33463E),
    chipBg = Color(0xFF1B2B25),
    chipInk = Color(0xFFC6DBD0),
    thinkOn = Color(0xFF29483D),
    thumbBg = Color(0xFF1E2F29),
    thumbStroke = Color(0xFF2D423A),
    undatedTaskRing = Color(0xFF5E7E70),
    doneTaskFill = Color(0xFF437660),
)

/** 山里的颜色：页库、搜索、索问。文字永远是浅色。 */
internal data class Inside(val top: Color, val middle: Color, val low: Color, val ridge: Color, val ridgeLow: Color,
                           val ink: Color, val dim: Color, val accent: Color, val field: Color, val card: Color,
                           val prompt: Color = Color(0x17FFFFFF), val fieldHint: Color = Color(0xFFC6D9CF),
                           val fieldIcon: Color = Color(0xFFD6E5DD), val dimOnGround: Color = dim)

internal val InsideDay = Inside(Color(0xFF1C5043), Color(0xFF143E35), Color(0xFF123A31), Color(0xFF0E3129), Color(0xFF0A251F),
    Color(0xFFF1F6F3), Color(0xFFC8DCD2), Color(0xFFF6B493), Color(0x1FFFFFFF), Color(0xFF0E3129),
    dimOnGround = Color(0xFFB4CCC1))
internal val InsideNight = Inside(Color(0xFF10332B), Color(0xFF0B2620), Color(0xFF081C18), Color(0xFF071915), Color(0xFF05120F),
    Color(0xFFE8EFEA), Color(0xFFA3BBB0), Color(0xFFF6B493), Color(0x1FFFFFFF), Color(0xFF071B16))

internal val LocalTones = staticCompositionLocalOf { Day }
internal val tones: Tones @Composable get() = LocalTones.current
internal val inside: Inside @Composable get() = if (tones.dark) InsideNight else InsideDay

/** 楷体只写用户记下的内容，系统黑体写拾页说的话。 */
internal val KaiFamily = FontFamily(Font(R.font.shiye_kai_regular, FontWeight.Normal), Font(R.font.shiye_kai_medium, FontWeight.Medium))
private val ChineseSans = LocaleList(Locale("zh-Hans"))

@Composable
internal fun SunsetTheme(dark: Boolean, content: @Composable () -> Unit) = ShiyeTheme(darkTheme = dark) {
    // 日期选择框等 Material 自带的字也按简体中文选系统黑体。
    MaterialTheme(MaterialTheme.colorScheme, MaterialTheme.shapes, MaterialTheme.typography.chinese()) {
        CompositionLocalProvider(LocalTones provides if (dark) Night else Day, content = content)
    }
}

private fun TextStyle.chinese() = copy(fontFamily = FontFamily.SansSerif, localeList = ChineseSans)

private fun Typography.chinese() = Typography(
    displayLarge.chinese(), displayMedium.chinese(), displaySmall.chinese(),
    headlineLarge.chinese(), headlineMedium.chinese(), headlineSmall.chinese(),
    titleLarge.chinese(), titleMedium.chinese(), titleSmall.chinese(),
    bodyLarge.chinese(), bodyMedium.chinese(), bodySmall.chinese(),
    labelLarge.chinese(), labelMedium.chinese(), labelSmall.chinese())

internal fun kaiStyle(size: Float, color: Color, medium: Boolean = false, line: Float = 1.42f) = TextStyle(
    color = color, fontFamily = KaiFamily, fontSize = size.sp, lineHeight = line.em,
    fontWeight = if (medium) FontWeight.Medium else FontWeight.Normal)

internal fun sayStyle(size: Float, color: Color, strong: Boolean = false, line: Float = 1.6f) = TextStyle(
    color = color, fontFamily = FontFamily.SansSerif, localeList = ChineseSans,
    fontSize = size.sp, lineHeight = line.em, fontWeight = if (strong) FontWeight.Medium else FontWeight.Normal)

/** 开头的书名号、引号向左挂 [by]：整段左移后，折行再缩回同样的距离，和别的字对齐。 */
@Composable
internal fun TextStyle.hanging(by: Dp): TextStyle =
    if (by == 0.dp) this else copy(textIndent = TextIndent(restLine = with(LocalDensity.current) { by.toSp() }))

/** 用户写下的内容。 */
@Composable
internal fun Kai(text: String, size: Float, modifier: Modifier = Modifier, color: Color = tones.ink, medium: Boolean = false,
                 lines: Int = Int.MAX_VALUE, line: Float = 1.42f, struck: Boolean = false, hang: Dp = 0.dp,
                 onLayout: (TextLayoutResult) -> Unit = {}) =
    Text(text, modifier, style = kaiStyle(size, color, medium, line).hanging(hang), maxLines = lines, overflow = TextOverflow.Ellipsis,
        textDecoration = if (struck) TextDecoration.LineThrough else null, onTextLayout = onLayout)

/** 拾页说的话。 */
@Composable
internal fun Say(text: String, size: Float = 15f, modifier: Modifier = Modifier, color: Color = tones.ink, strong: Boolean = false,
                 lines: Int = Int.MAX_VALUE, line: Float = 1.6f, align: TextAlign? = null) =
    Text(text, modifier, style = sayStyle(size, color, strong, line),
        maxLines = lines, overflow = TextOverflow.Ellipsis, textAlign = align)
