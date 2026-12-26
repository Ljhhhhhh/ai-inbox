package app.fubiao.mobile

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.animation.*
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

enum class ThemeMode(val key: String, val label: String) {
    system("system", "跟随系统"),
    light("light", "浅色"),
    dark("dark", "深色");

    companion object {
        fun from(value: String): ThemeMode = entries.firstOrNull { it.key == value } ?: system
    }
}

@Immutable
data class FubiaoColors(
    val pine: Color,
    val onPine: Color,
    val paper: Color,
    /** 只用于品牌标记、光标和「需要你处理」的图形。文字用 [orangeText]。 */
    val orange: Color,
    /** 橙色小字。浅色下加深，在纸面和白卡片上都有 4.5:1；暖色底上的小字用 [rust]。 */
    val orangeText: Color,
    val ink: Color,
    val quiet: Color,
    val moss: Color,
    val composerBar: Color,
    val composerSurface: Color,
    val composerChip: Color,
    val composerBorder: Color,
    val elevated: Color,
    val rule: Color,
    val warm: Color,
    val rust: Color,
    val blue: Color,
    val amber: Color,
    val violet: Color,
    val green: Color,
    val warmRule: Color
)

val LightFubiaoColors = FubiaoColors(
    pine = Color(0xFF143E35),
    onPine = Color(0xFFFCFBF6),
    paper = Color(0xFFFCFBF6),
    orange = Color(0xFFDA532B),
    orangeText = Color(0xFFB83F1C),
    ink = Color(0xFF1C302A),
    quiet = Color(0xFF52665E),
    moss = Color(0xFFE3EEE6),
    composerBar = Color(0xFFEFF4F0),
    composerSurface = Color(0xFFFFFFFF),
    composerChip = Color(0xFFEFF3EE),
    composerBorder = Color(0xFFD1DBD2),
    elevated = Color(0xFFFFFFFF),
    rule = Color(0xFFD1DBD2),
    warm = Color(0xFFF7EDE3),
    rust = Color(0xFF9B371E),
    blue = Color(0xFF286095), amber = Color(0xFF925400),
    violet = Color(0xFF725198), green = Color(0xFF24705A),
    warmRule = Color(0xFFEBD3BE)
)

val DarkFubiaoColors = FubiaoColors(
    pine = Color(0xFF8CC5B3),
    onPine = Color(0xFF0E241E),
    paper = Color(0xFF111816),
    orange = Color(0xFFEB6F49),
    orangeText = Color(0xFFEB6F49),
    ink = Color(0xFFE6ECE8),
    quiet = Color(0xFF94A8A0),
    moss = Color(0xFF1B2824),
    composerBar = Color(0xFF17221E),
    composerSurface = Color(0xFF1D2A26),
    composerChip = Color(0xFF283933),
    composerBorder = Color(0xFF2F433C),
    elevated = Color(0xFF21302B),
    rule = Color(0xFF2A3B35),
    warm = Color(0xFF33201A),
    rust = Color(0xFFF29579),
    blue = Color(0xFF91C5FC), amber = Color(0xFFF4BA62),
    violet = Color(0xFFC6A7EF), green = Color(0xFF81CDB0),
    warmRule = Color(0xFF5A3326)
)

private val LocalFubiaoColors = staticCompositionLocalOf { LightFubiaoColors }

val FubiaoPalette: FubiaoColors
    @Composable get() = LocalFubiaoColors.current

private val shape = RoundedCornerShape(14.dp)
@Composable
fun FubiaoTheme(darkTheme: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    val colors = if (darkTheme) DarkFubiaoColors else LightFubiaoColors
    val scheme = if (darkTheme) {
        darkColorScheme(
            primary = colors.pine,
            onPrimary = colors.onPine,
            secondary = colors.quiet,
            primaryContainer = colors.moss,
            onPrimaryContainer = colors.pine,
            secondaryContainer = colors.moss,
            onSecondaryContainer = colors.pine,
            onSecondary = colors.paper,
            background = colors.paper,
            onBackground = colors.ink,
            surface = colors.paper,
            onSurface = colors.ink,
            surfaceVariant = colors.moss,
            onSurfaceVariant = colors.quiet,
            surfaceContainerLowest = colors.paper,
            surfaceContainerLow = colors.moss,
            surfaceContainer = colors.moss,
            surfaceContainerHigh = colors.elevated,
            surfaceContainerHighest = colors.elevated,
            outline = colors.quiet,
            outlineVariant = colors.rule,
            error = colors.rust,
            onError = colors.onPine,
            errorContainer = colors.warm,
            onErrorContainer = colors.rust
        )
    } else {
        lightColorScheme(
            primary = colors.pine,
            onPrimary = colors.onPine,
            secondary = colors.quiet,
            primaryContainer = colors.moss,
            onPrimaryContainer = colors.pine,
            secondaryContainer = colors.moss,
            onSecondaryContainer = colors.pine,
            background = colors.paper,
            onBackground = colors.ink,
            surface = colors.paper,
            onSurface = colors.ink,
            surfaceVariant = colors.moss,
            onSurfaceVariant = colors.quiet,
            surfaceContainerLowest = colors.paper,
            surfaceContainerLow = colors.moss,
            surfaceContainer = colors.moss,
            surfaceContainerHigh = colors.elevated,
            surfaceContainerHighest = colors.elevated,
            outline = colors.quiet,
            outlineVariant = colors.rule,
            error = colors.rust,
            errorContainer = colors.warm,
            onErrorContainer = colors.rust
        )
    }
    CompositionLocalProvider(LocalFubiaoColors provides colors) {
        MaterialTheme(
            colorScheme = scheme,
            typography = Typography(
                bodyLarge = TextStyle(fontFamily = FontFamily.SansSerif, fontSize = 16.sp, lineHeight = 25.sp),
                bodyMedium = TextStyle(fontFamily = FontFamily.SansSerif, fontSize = 15.sp, lineHeight = 23.sp),
                bodySmall = TextStyle(fontFamily = FontFamily.SansSerif, fontSize = 13.sp, lineHeight = 19.sp),
                titleMedium = TextStyle(fontFamily = FontFamily.SansSerif, fontSize = 15.sp, fontWeight = FontWeight.Medium, lineHeight = 22.sp),
                labelLarge = TextStyle(fontFamily = FontFamily.SansSerif, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
            ),
            content = content
        )
    }
}

@Composable
fun Meta(text: String) =
    Text(text, color = FubiaoPalette.quiet, style = MaterialTheme.typography.bodySmall)

@Composable
fun Field(value: String, update: (String) -> Unit, label: String, lines: Int = 1, secret: Boolean = false) =
    OutlinedTextField(value = value, onValueChange = update, singleLine = lines == 1, minLines = lines,
        visualTransformation = if (secret) androidx.compose.ui.text.input.PasswordVisualTransformation()
            else androidx.compose.ui.text.input.VisualTransformation.None,
        label = { Text(label) }, shape = shape, modifier = Modifier.fillMaxWidth())

fun displayTime(value: String, zone: String = "", pattern: String = "M 月 d 日 HH:mm"): String = runCatching {
    val id = if (zone.isBlank()) ZoneId.systemDefault() else ZoneId.of(zone)
    DateTimeFormatter.ofPattern(pattern, Locale.SIMPLIFIED_CHINESE).format(Instant.parse(value).atZone(id))
}.getOrDefault("")

fun openLink(context: Context, value: String): Boolean = runCatching {
    val uri = Uri.parse(value)
    require(uri.scheme in listOf("https", "http"))
    context.startActivity(Intent(Intent.ACTION_VIEW, uri))
}.isSuccess

fun cached(store: Store, key: String): JSONObject =
    runCatching { JSONObject(store.get(key)) }.getOrDefault(JSONObject())
