package app.fubiao.mobile.sunset

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.Typography
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.intl.Locale
import androidx.compose.ui.text.intl.LocaleList
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextIndent
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import app.fubiao.mobile.Kind
import app.fubiao.mobile.FubiaoTheme

/** 一类记录或一种状态在图标底板上的一对颜色。 */
internal data class Tile(val bg: Color, val ink: Color)

/**
 * 「浮标」的颜色，规范见 docs/android-fubiao.md。页面里不写 Color(0x…)，都从这里取。
 * 海景自己的颜色在 SeaPaths，不进这张表。
 */
internal data class Tones(
    val dark: Boolean,
    /** 纸面、浮层面。 */
    val paper: Color, val raised: Color,
    val ink: Color, val body: Color, val sub: Color, val hint: Color,
    /** 能点的字、线性图标、浮标说话的小标题。 */
    val teal: Color,
    /** 实心主按钮。文字颜色用 [onFill]，不要拿 [fill] 写字，夜里看不清。 */
    val fill: Color, val fillPressed: Color, val onFill: Color,
    /** 浅底：薄荷给原话和关联，雾灰给输入框和次要按钮，暖色给待处理，淡红给出错。 */
    val mint: Color, val field: Color, val warn: Color, val err: Color,
    val line: Color, val stroke: Color, val grab: Color,
    /** 到期、没存成。[cancel] 是上滑取消时的实心底。 */
    val rust: Color, val cancel: Color,
    val toast: Color, val toastAct: Color, val toastErr: Color,
    val trackOff: Color, val scrim: Color,
    val read: Tile, val idea: Tile, val task: Tile, val note: Tile, val due: Tile,
    val good: Color, val fair: Color, val goodBar: Color, val fairBar: Color, val warnBar: Color, val muteBar: Color,
    /** 直接写在海景天空上的字。 */
    val onSky: Color, val onSkyLink: Color, val onSkyTeal: Color, val onSkyDue: Color,
) {
    fun tile(kind: Kind): Tile = when (kind) {
        Kind.article -> read
        Kind.idea -> idea
        Kind.task -> task
        Kind.note -> note
    }

    fun kindColor(kind: Kind): Color = tile(kind).ink

    fun tabColor(tab: LibraryTab): Color = when (tab) {
        LibraryTab.All -> teal
        LibraryTab.Article -> read.ink
        LibraryTab.Idea -> idea.ink
        LibraryTab.Task -> task.ink
        LibraryTab.Note -> note.ink
    }
}

private fun rgb(v: Int) = Color(0xFF000000 or v.toLong())

internal val Day = Tones(
    dark = false,
    paper = rgb(0xFFFEFB), raised = rgb(0xFFFFFF),
    ink = rgb(0x132F37), body = rgb(0x2B454C), sub = rgb(0x536A70), hint = rgb(0x5A6F73),
    teal = rgb(0x006D6B), fill = rgb(0x14575A), fillPressed = rgb(0x0E4346), onFill = Color.White,
    mint = rgb(0xE4F3EF), field = rgb(0xEDF3F1), warn = rgb(0xFFF0E2), err = rgb(0xF9E6DE),
    line = rgb(0xE6ECE9), stroke = rgb(0xDFE9E5), grab = rgb(0xD6E2DF),
    rust = rgb(0xA8431F), cancel = rgb(0xB54B28),
    toast = rgb(0x153D41), toastAct = rgb(0xADF2DA), toastErr = rgb(0x924128),
    trackOff = rgb(0x7F9290), scrim = Color(0x3D0E2632),
    read = Tile(rgb(0xE1EFF6), rgb(0x2A6A8C)), idea = Tile(rgb(0xEBE9FA), rgb(0x6A58A6)),
    task = Tile(rgb(0xDBF2E9), rgb(0x006D6B)), note = Tile(rgb(0xFAEEDB), rgb(0x8F5A1E)), due = Tile(rgb(0xFBE5DA), rgb(0xA8431F)),
    good = rgb(0x1F7A57), fair = rgb(0x8A5A12), goodBar = rgb(0x3B957C), fairBar = rgb(0xB7802A), warnBar = rgb(0xC25232), muteBar = rgb(0xBCCAC5),
    onSky = rgb(0x132F37), onSkyLink = rgb(0x2F5053), onSkyTeal = rgb(0x006D6B), onSkyDue = rgb(0xA8431F),
)

internal val Night = Tones(
    dark = true,
    paper = rgb(0x0F252C), raised = rgb(0x17313A),
    ink = rgb(0xF2F4EA), body = rgb(0xD5DFDA), sub = rgb(0xA6C4C2), hint = rgb(0x9FBAB8),
    teal = rgb(0x9EE0CD), fill = rgb(0x227168), fillPressed = rgb(0x1B5C55), onFill = Color.White,
    mint = rgb(0x1C3E41), field = rgb(0x1E3841), warn = rgb(0x3A2E28), err = rgb(0x43291F),
    line = rgb(0x274049), stroke = rgb(0x2A4C53), grab = rgb(0x3B5A60),
    rust = rgb(0xFFB08F), cancel = rgb(0xB54B28),
    toast = rgb(0x2A4C53), toastAct = rgb(0xADF2DA), toastErr = rgb(0x924128),
    trackOff = rgb(0x7F9B99), scrim = Color(0x8006141A),
    read = Tile(rgb(0x1B3D4E), rgb(0x8CC4E3)), idea = Tile(rgb(0x332F4E), rgb(0xC2B5EE)),
    task = Tile(rgb(0x1C4542), rgb(0x9EE0CD)), note = Tile(rgb(0x42341F), rgb(0xEDC189)), due = Tile(rgb(0x4A2E24), rgb(0xFFB08F)),
    good = rgb(0x8FD6B8), fair = rgb(0xEDC189), goodBar = rgb(0x5FB595), fairBar = rgb(0xC79A55), warnBar = rgb(0xE08A6B), muteBar = rgb(0x3F5B60),
    onSky = rgb(0xF2F4EA), onSkyLink = rgb(0xDCE8E2), onSkyTeal = rgb(0xDCE8E2), onSkyDue = rgb(0xFFC2A6),
)

internal val LocalTones = staticCompositionLocalOf { Day }
internal val tones: Tones @Composable get() = LocalTones.current

private val ChineseSans = LocaleList(Locale("zh-Hans"))

@Composable
internal fun SunsetTheme(dark: Boolean, content: @Composable () -> Unit) = FubiaoTheme(darkTheme = dark) {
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

internal fun sayStyle(size: Float, color: Color, strong: Boolean = false, line: Float = 1.6f) = TextStyle(
    color = color, fontFamily = FontFamily.SansSerif, localeList = ChineseSans,
    fontSize = size.sp, lineHeight = line.em, fontWeight = if (strong) FontWeight.Medium else FontWeight.Normal)

/** 开头的书名号、引号向左挂 [by]：整段左移后，折行再缩回同样的距离，和别的字对齐。 */
@Composable
internal fun TextStyle.hanging(by: Dp): TextStyle =
    if (by == 0.dp) this else copy(textIndent = TextIndent(restLine = with(LocalDensity.current) { by.toSp() }))

/** 浮标说的话。 */
@Composable
internal fun Say(text: String, size: Float = 15f, modifier: Modifier = Modifier, color: Color = tones.ink, strong: Boolean = false,
                 lines: Int = Int.MAX_VALUE, line: Float = 1.6f, align: TextAlign? = null) =
    Text(text, modifier, style = sayStyle(size, color, strong, line),
        maxLines = lines, overflow = TextOverflow.Ellipsis, textAlign = align)

/** 选时间页某时刻的天空与天体状态。 */
internal data class TimeSkyLook(
    val stops: List<Pair<Float, Color>>,
    val nightAtmosphere: Float,
    val isMoon: Boolean,
    val sunTop: Color,
    val sunBottom: Color,
    val celestialAlpha: Float,
)

private val TimeDaySky = listOf(
    0.00f to rgb(0xD9F1F5),
    0.45f to rgb(0xEAF4EE),
    0.78f to rgb(0xFFF1D4),
    1.00f to rgb(0xFFE4BD),
)
private val TimeGoldenSky = listOf(
    0.00f to rgb(0xEBD3DC),
    0.45f to rgb(0xF6C8B8),
    0.78f to rgb(0xF8AF8C),
    1.00f to rgb(0xF39671),
)
private val TimeEarlyDuskSky = listOf(
    0.00f to rgb(0x4E3B68),
    0.45f to rgb(0x9C5979),
    0.78f to rgb(0xE3857E),
    1.00f to rgb(0xF7AE82),
)
private val TimeDeepDuskSky = listOf(
    0.00f to rgb(0x2C2B54),
    0.45f to rgb(0x624670),
    0.78f to rgb(0xB86B7D),
    1.00f to rgb(0xEA9677),
)
private val TimeNightSky = listOf(
    0.00f to rgb(0x0A233A),
    0.57f to rgb(0x1B4261),
    0.83f to rgb(0x525B7C),
    1.00f to rgb(0xD3816E),
)

private val SunDayTop = rgb(0xFF9366)
private val SunDayBottom = rgb(0xFFCC81)
private val SunPaleTop = rgb(0xFFBA86)
private val SunPaleBottom = rgb(0xFFE2B8)
internal val MoonDiscColor = rgb(0xFFF0C9)

private fun lerpStops(
    a: List<Pair<Float, Color>>,
    b: List<Pair<Float, Color>>,
    t: Float,
): List<Pair<Float, Color>> {
    val f = t.coerceIn(0f, 1f)
    return List(a.size) { i ->
        (a[i].first + (b[i].first - a[i].first) * f) to androidx.compose.ui.graphics.lerp(a[i].second, b[i].second, f)
    }
}

internal fun contrastRatio(a: Color, b: Color): Float {
    val la = a.luminance()
    val lb = b.luminance()
    val high = maxOf(la, lb)
    val low = minOf(la, lb)
    return (high + 0.05f) / (low + 0.05f)
}

/** 按实际顶部天色决定标题和状态栏用浅色（夜）还是深色（日）。 */
internal fun isDarkSkyColor(skyTop: Color): Boolean =
    contrastRatio(Night.onSky, skyTop) > contrastRatio(Day.onSky, skyTop)

/**
 * 连续选时的天色与日月：
 * 白天 -> 暖橙粉黄昏 -> 紫红暮色（日头先落、变淡橙） -> 入夜后才出月亮；清晨反向过渡。
 * 任一时刻只有一个天体，顶部天色避开灰蓝低对比区，标题对比恒 >= 4.5。
 */
internal fun timeSkyLook(hour: Float): TimeSkyLook {
    val h = ((hour % 24f) + 24f) % 24f
    return when {
        // 深夜（00:00..04:45, 19:45..24:00）：满夜、只有月亮
        h < 4.75f || h >= 19.75f -> TimeSkyLook(
            stops = TimeNightSky, nightAtmosphere = 1f, isMoon = true,
            sunTop = SunPaleTop, sunBottom = SunPaleBottom, celestialAlpha = 1f,
        )
        // 拂晓前（04:45..05:30）：夜色微暖，仍是月亮
        h < 5.5f -> {
            val t = (h - 4.75f) / 0.75f
            TimeSkyLook(
                stops = lerpStops(TimeNightSky, TimeDeepDuskSky, t),
                nightAtmosphere = 1f - 0.35f * t, isMoon = true,
                sunTop = SunPaleTop, sunBottom = SunPaleBottom, celestialAlpha = 1f,
            )
        }
        // 清晨日出（05:30..06:30）：月亮退去，淡橙日头升起并转为晴天
        h < 6.5f -> {
            val t = (h - 5.5f) / 1.0f
            TimeSkyLook(
                stops = lerpStops(TimeGoldenSky, TimeDaySky, t),
                nightAtmosphere = 0f, isMoon = false,
                sunTop = androidx.compose.ui.graphics.lerp(SunPaleTop, SunDayTop, t),
                sunBottom = androidx.compose.ui.graphics.lerp(SunPaleBottom, SunDayBottom, t),
                celestialAlpha = 1f,
            )
        }
        // 白天（06:30..17:00）
        h < 17.0f -> TimeSkyLook(
            stops = TimeDaySky, nightAtmosphere = 0f, isMoon = false,
            sunTop = SunDayTop, sunBottom = SunDayBottom, celestialAlpha = 1f,
        )
        // 晚霞初起（17:00..18:15）：晴天转暖橙粉，日头渐淡橙
        h < 18.25f -> {
            val t = (h - 17.0f) / 1.25f
            TimeSkyLook(
                stops = lerpStops(TimeDaySky, TimeGoldenSky, t),
                nightAtmosphere = 0f, isMoon = false,
                sunTop = androidx.compose.ui.graphics.lerp(SunDayTop, SunPaleTop, t * 0.7f),
                sunBottom = androidx.compose.ui.graphics.lerp(SunDayBottom, SunPaleBottom, t * 0.7f),
                celestialAlpha = 1f,
            )
        }
        // 傍晚暮色（18:15..19:00）：上紫下橙粉，日头变淡橙低落，尚未出月
        h < 19.0f -> {
            val t = (h - 18.25f) / 0.75f
            TimeSkyLook(
                stops = lerpStops(TimeEarlyDuskSky, TimeDeepDuskSky, t),
                nightAtmosphere = 0.25f + 0.40f * t, isMoon = false,
                sunTop = androidx.compose.ui.graphics.lerp(SunDayTop, SunPaleTop, 0.7f + 0.3f * t),
                sunBottom = androidx.compose.ui.graphics.lerp(SunDayBottom, SunPaleBottom, 0.7f + 0.3f * t),
                celestialAlpha = 0.96f - 0.14f * t,
            )
        }
        // 入夜（19:00..19:45）：日头已落，月亮升起，暮紫融进夜蓝
        else -> {
            val t = (h - 19.0f) / 0.75f
            TimeSkyLook(
                stops = lerpStops(TimeDeepDuskSky, TimeNightSky, t),
                nightAtmosphere = 0.65f + 0.35f * t, isMoon = true,
                sunTop = SunPaleTop, sunBottom = SunPaleBottom, celestialAlpha = 1f,
            )
        }
    }
}

/** 连续选时的天色。两端用海景组件自己的日景和夜景，中间为暖暮色。 */
internal fun twilightSky(night: Float): List<Pair<Float, Color>>? = when {
    night <= .001f || night >= .999f -> null
    night < 0.5f -> lerpStops(TimeDaySky, TimeEarlyDuskSky, night * 2f)
    else -> lerpStops(TimeEarlyDuskSky, TimeNightSky, (night - 0.5f) * 2f)
}
