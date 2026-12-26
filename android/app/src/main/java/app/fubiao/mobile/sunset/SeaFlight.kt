package app.fubiao.mobile.sunset

import androidx.compose.animation.core.AnimationVector1D
import androidx.compose.animation.core.TargetBasedAnimation
import androidx.compose.animation.core.VectorConverter
import androidx.compose.animation.core.spring
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sign
import kotlin.math.sin

/**
 * 「海面待办落进列表」的纯计算（docs/android-fubiao.md「动效」）：弹簧、各阶段姿态、几何。
 * 这里不碰界面，时间一律用起飞后的毫秒数。
 */

/** 过行程三分之一就认定方向，往回也是三分之一。 */
internal const val SeaCommitFraction = 1f / 3f

internal data class SeaSpring(val damping: Float, val stiffness: Float)

internal object SeaSprings {
    val Paper = SeaSpring(0.92f, 340f)
    val Bounce = SeaSpring(0.80f, 420f)

    val CardDown = SeaSpring(0.76f, 380f)
    val TextXDown = SeaSpring(0.90f, 520f)
    val SizeDown = SeaSpring(0.86f, 480f)
    val Badge = SeaSpring(0.62f, 620f)
    val GapDown = SeaSpring(0.82f, 420f)

    val TextUp = SeaSpring(0.88f, 170f)
    val CardUp = SeaSpring(0.82f, 260f)
    val GapUp = SeaSpring(0.90f, 520f)
}

/** 一段弹簧：给时间出位置和速度（单位每秒）。 */
internal class SeaTrack(
    from: Float,
    private val to: Float,
    velocity: Float,
    params: SeaSpring,
    private val delayMs: Float = 0f,
    threshold: Float = 0.001f,
) {
    private val run = TargetBasedAnimation(
        spring(params.damping, params.stiffness, threshold),
        Float.VectorConverter,
        from,
        to,
        AnimationVector1D(velocity),
    )
    val endMs: Float = delayMs + run.durationNanos / 1_000_000f

    private fun nanos(ms: Float) = ((ms - delayMs).coerceAtLeast(0f) * 1_000_000f).toLong()

    fun value(ms: Float): Float = if (ms >= endMs) to else run.getValueFromNanos(nanos(ms))

    fun velocity(ms: Float): Float =
        if (ms >= endMs || ms < delayMs) 0f else run.getVelocityVectorFromNanos(nanos(ms)).value
}

/** 姿态里的各路数值。0 是海面那一端，1 是列表行那一端。 */
internal object SeaCh {
    const val X = 0       // 时间、标题的位置
    const val TITLE = 1   // 标题字号
    const val TIME = 2    // 时间字号
    const val Y = 3       // 行卡纵向
    const val BADGE = 4   // 绿底板出现
    const val CARD = 5    // 行卡底和投影的不透明度
    const val REST = 6    // 列表第一行其余内容（第二行等）
    const val LABEL = 7   // 海面小标签
    const val PILL = 8    // 「完成」
    const val GHOST = 9   // 「改时间」
    const val LIFT = 10   // 行卡浮起（dp，向上为负）
    const val GAP = 11    // 之后五路是列表让位，逐行错开
    const val ROWS = 5
    const val COUNT = GAP + ROWS
}

/** 停稳时的姿态：展开在海面，收起在列表第一行。 */
internal fun seaRestPose(collapsed: Boolean): FloatArray {
    val pose = FloatArray(SeaCh.COUNT)
    val row = if (collapsed) 1f else 0f
    pose[SeaCh.X] = row
    pose[SeaCh.TITLE] = row
    pose[SeaCh.TIME] = row
    pose[SeaCh.Y] = row
    pose[SeaCh.BADGE] = row
    pose[SeaCh.REST] = row
    pose[SeaCh.LABEL] = 1f - row
    pose[SeaCh.PILL] = 1f - row
    pose[SeaCh.GHOST] = 1f - row
    for (i in 0 until SeaCh.ROWS) pose[SeaCh.GAP + i] = row
    return pose
}

private fun linear(from: Float, to: Float, ms: Float, start: Float, duration: Float): Float =
    from + (to - from) * ((ms - start) / duration).coerceIn(0f, 1f)

/**
 * 过线后的一程。[from]、[velocity] 是过线那一刻的姿态和速度，所以中途折返能接着走。
 */
internal class SeaLeg(
    private val from: FloatArray,
    velocity: FloatArray,
    val collapsing: Boolean,
) {
    private val tracks = arrayOfNulls<SeaTrack>(SeaCh.COUNT)

    /** 收起时行卡落到位的时刻。 */
    val landMs: Float

    /** 展开时行卡离开纸面的时刻，离开后约 105 ms 淡掉；由飞行层按实际几何报上来。 */
    var leftPaperMs: Float = Float.NaN

    val endMs: Float

    init {
        val to = seaRestPose(collapsing)
        fun track(ch: Int, params: SeaSpring, delay: Float = 0f) {
            tracks[ch] = SeaTrack(from[ch], to[ch], velocity[ch], params, delay)
        }
        if (collapsing) {
            track(SeaCh.X, SeaSprings.TextXDown)
            track(SeaCh.TITLE, SeaSprings.SizeDown)
            track(SeaCh.TIME, SeaSprings.SizeDown)
            track(SeaCh.Y, SeaSprings.CardDown)
            track(SeaCh.BADGE, SeaSprings.Badge)
            track(SeaCh.LIFT, SeaSprings.CardDown)
            for (i in 0 until SeaCh.ROWS) track(SeaCh.GAP + i, SeaSprings.GapDown, 16f * i)
        } else {
            track(SeaCh.X, SeaSprings.TextUp)
            track(SeaCh.TITLE, SeaSprings.TextUp)
            track(SeaCh.TIME, SeaSprings.TextUp)
            track(SeaCh.Y, SeaSprings.CardUp)
            track(SeaCh.LIFT, SeaSprings.CardUp)
            for (i in 0 until SeaCh.ROWS) track(SeaCh.GAP + i, SeaSprings.GapUp, 8f * i)
        }
        var land = 0f
        if (collapsing) {
            val card = tracks[SeaCh.Y]!!
            val gap = tracks[SeaCh.GAP]!!
            while (land < 600f && (card.value(land) < 0.995f || gap.value(land) < 0.97f)) land += 4f
        }
        landMs = land
        val springs = tracks.maxOf { it?.endMs ?: 0f }
        // 收起：卡底淡出和下面三行下沉；展开：标签和按钮淡入。
        endMs = max(springs, if (collapsing) land + 16f * 2 + DipMs else 620f)
    }

    fun value(ch: Int, ms: Float): Float {
        tracks[ch]?.let { return it.value(ms) }
        val start = from[ch]
        return if (collapsing) {
            when (ch) {
                SeaCh.CARD -> if (ms < landMs + 60f) linear(start, 1f, ms, 0f, 60f) else linear(1f, 0f, ms, landMs + 60f, 140f)
                SeaCh.REST -> if (ms < landMs) linear(start, 0f, ms, 0f, 45f) else 1f
                SeaCh.LABEL -> linear(start, 0f, ms, 0f, 100f)
                SeaCh.PILL, SeaCh.GHOST -> linear(start, 0f, ms, 0f, 80f)
                else -> start
            }
        } else {
            when (ch) {
                SeaCh.CARD -> {
                    // 探测不到离开纸面时（纸面还没走开），也不让卡一直盖在海面上。
                    val left = if (leftPaperMs.isNaN()) 260f else min(leftPaperMs, 260f)
                    linear(start, 1f, ms, 0f, 40f) * linear(1f, 0f, ms, left, 105f)
                }
                SeaCh.BADGE, SeaCh.REST -> linear(start, 0f, ms, 0f, 45f)
                SeaCh.LABEL -> linear(start, 1f, ms, 440f, 180f)
                SeaCh.PILL -> linear(start, 1f, ms, 370f, 150f)
                SeaCh.GHOST -> linear(start, 1f, ms, 410f, 150f)
                else -> start
            }
        }
    }

    fun velocity(ch: Int, ms: Float): Float = tracks[ch]?.velocity(ms) ?: 0f

    fun pose(ms: Float): FloatArray = FloatArray(SeaCh.COUNT) { value(it, ms) }

    /** 展开时卡下沿从整行收到标题下面的进度。 */
    fun shrink(ms: Float): Float = if (collapsing) 0f else linear(0f, 1f, ms, 40f, 50f)

    /** 落定时行卡压到 .985 再回 1。 */
    fun squash(ms: Float): Float = if (collapsing) 1f - 0.015f * bump(ms - landMs, 160f) else 1f

    /** 落定时下面三行依次下沉（dp）。 */
    fun rowDip(index: Int, ms: Float): Float {
        if (!collapsing || index !in DipDp.indices) return 0f
        return DipDp[index] * bump(ms - landMs - 16f * index, DipMs)
    }

    private fun bump(ms: Float, duration: Float): Float =
        if (ms <= 0f || ms >= duration) 0f else sin(PI.toFloat() * ms / duration)

    private companion object {
        val DipDp = floatArrayOf(3.6f, 2.8f, 2.0f)
        const val DipMs = 220f
    }
}

/** 跟手时时间字号走到约 36 sp：(48 − 36) / (48 − 12.5)。 */
internal const val SeaFollowTimeShare = 12f / 35.5f
private const val SeaFollowShare = 0.4f

/**
 * 手指带出的变形，叠在停稳姿态或正在走的一程上。[t] 是离开当前停靠端的量，1 表示走到三分之一行程；
 * [collapsed] 是当前停靠端。展开端的弹回允许略小于 0，带一点过冲。
 */
internal fun seaApplyDrag(pose: FloatArray, collapsed: Boolean, t: Float) {
    if (!collapsed) {
        pose[SeaCh.X] += (1f - pose[SeaCh.X]) * SeaFollowShare * t
        pose[SeaCh.TITLE] += (1f - pose[SeaCh.TITLE]) * SeaFollowShare * t
        pose[SeaCh.TIME] += (1f - pose[SeaCh.TIME]) * SeaFollowTimeShare * t
        pose[SeaCh.CARD] = max(pose[SeaCh.CARD], ((t - 0.6f) / 0.4f).coerceIn(0f, 1f))
        // 按钮在行程四分之一内淡完，也就是 t = 0.75。
        val keep = (1f - t * SeaCommitFraction / 0.25f).coerceIn(0f, 1f)
        pose[SeaCh.PILL] *= keep
        pose[SeaCh.GHOST] *= keep
    } else {
        val u = t.coerceIn(0f, 1f)
        for (i in 0 until SeaCh.ROWS) pose[SeaCh.GAP + i] *= 1f - 0.35f * u
        val card = (u / 0.4f).coerceIn(0f, 1f)
        pose[SeaCh.CARD] = max(pose[SeaCh.CARD], card)
        pose[SeaCh.REST] *= 1f - card
        pose[SeaCh.LIFT] -= 6f * u
    }
}

/** 过线那一刻各路的速度：正在走的弹簧速度加上手指带动的部分。[tDot] 是 t 的变化率（每秒）。 */
internal fun seaDragVelocity(base: FloatArray, baseVelocity: FloatArray, collapsed: Boolean, t: Float, tDot: Float): FloatArray {
    val out = baseVelocity.copyOf()
    if (!collapsed) {
        fun follow(ch: Int, share: Float) {
            out[ch] = baseVelocity[ch] * (1f - share * t) + (1f - base[ch]) * share * tDot
        }
        follow(SeaCh.X, SeaFollowShare)
        follow(SeaCh.TITLE, SeaFollowShare)
        follow(SeaCh.TIME, SeaFollowTimeShare)
    } else {
        for (i in 0 until SeaCh.ROWS) {
            val ch = SeaCh.GAP + i
            out[ch] = baseVelocity[ch] * (1f - 0.35f * t) - base[ch] * 0.35f * tDot
        }
    }
    return out
}

// ---------- 几何 ----------

/** 一段文字在屏幕上的框（px）。海面的用根坐标，行内的相对行左上角。 */
internal data class SeaBox(val x: Float, val top: Float, val width: Float, val height: Float, val baseline: Float)

internal data class SeaFlightInput(
    val screenWidth: Float,
    val dp: Float,
    val seaTime: SeaBox,
    val seaTitle: SeaBox,
    val rowTop: Float,
    val rowHeight: Float,
    val rowTitle: SeaBox,
    val rowTime: SeaBox,
    val rowTileCenterX: Float,
    val rowTileCenterY: Float,
)

/** 某一帧飞行层要画的东西。 */
internal data class SeaFlightFrame(
    val cardLeft: Float,
    val cardTop: Float,
    val cardRight: Float,
    val cardBottom: Float,
    val timeX: Float,
    val timeBaseline: Float,
    val timeScale: Float,
    val titleX: Float,
    val titleBaseline: Float,
    val titleScale: Float,
    /** 0 画海面排版的标题，1 画行内排版的标题；折行不同时靠这段短交叉淡化。 */
    val titleBlend: Float,
    val timeBlend: Float,
    val tileCenterX: Float,
    val tileCenterY: Float,
    /** 标题让开之前底板不露面，避免压字。 */
    val tileGate: Float,
)

/** 海面时间 48 sp、行内 12.5 sp；标题 17 sp、16 sp。 */
/**
 * 时间从海面缩到行内的比例。取两处实测宽度之比而不是字号比（两处字距不同），
 * 交叉淡化时两层同宽不重影，两端仍各自原大。
 */
internal val SeaFlightInput.timeRatio: Float
    get() = if (seaTime.width > 0f && rowTime.width > 0f) rowTime.width / seaTime.width else 12.5f / 48f
internal const val SeaTitleRatio = 16f / 17f

private fun mix(a: Float, b: Float, f: Float) = a + (b - a) * f

/**
 * 行卡和里面的文字。文字按「相对行卡」插值，所以全程在卡内；
 * 时间先横移后靠拢，标题先横移后抬高，两者不会撞上。
 */
internal fun seaFlightFrame(input: SeaFlightInput, pose: FloatArray, shrink: Float = 0f): SeaFlightFrame {
    val dp = input.dp
    val x = pose[SeaCh.X]
    val y = pose[SeaCh.Y]
    val title = pose[SeaCh.TITLE]
    val time = pose[SeaCh.TIME]

    val seaCardTop = input.seaTime.top - 10f * dp
    val seaCardBottom = input.seaTitle.top + input.seaTitle.height + 10f * dp
    val cardTop = mix(seaCardTop, input.rowTop, y) + pose[SeaCh.LIFT] * dp

    val titleScale = mix(1f, SeaTitleRatio, title)
    val timeScale = mix(1f, input.timeRatio, time)
    val titleBlend = ((x - 0.5f) / 0.2f).coerceIn(0f, 1f)
    val timeBlend = ((time - 0.7f) / 0.25f).coerceIn(0f, 1f)

    val timeAcross = if (x >= 1f) x else 1f - (1f - x).pow(1.6f)
    val timeX = mix(input.seaTime.x, input.rowTime.x, timeAcross)
    // 时间右移、上移都比标题早一步，下面升上来的长标题碰不到它。
    val timeRise = sign(x) * abs(x).pow(0.8f)
    val timeBaselineDy = mix(input.seaTime.top + input.seaTime.baseline - seaCardTop, input.rowTime.top + input.rowTime.baseline, timeRise)
    val titleX = mix(input.seaTitle.x, input.rowTitle.x, x)
    val titleBaselineDy = mix(
        input.seaTitle.top + input.seaTitle.baseline - seaCardTop,
        input.rowTitle.top + input.rowTitle.baseline,
        x * abs(x),
    )

    val titleBottom = mix(
        titleBaselineDy + (input.seaTitle.height - input.seaTitle.baseline) * titleScale,
        titleBaselineDy + (input.rowTitle.height - input.rowTitle.baseline) * titleScale / SeaTitleRatio,
        titleBlend,
    )
    val contentBottom = max(timeBaselineDy + 3f * dp, titleBottom)
    val tight = contentBottom + 8f * dp
    val height = mix(max(mix(seaCardBottom - seaCardTop, input.rowHeight, y), tight), tight, shrink)

    val tileCenterX = input.rowTileCenterX
    val tileRight = tileCenterX + 22f * dp
    return SeaFlightFrame(
        cardLeft = 8f * dp,
        cardTop = cardTop,
        cardRight = input.screenWidth - 8f * dp,
        cardBottom = cardTop + height,
        timeX = timeX,
        timeBaseline = cardTop + timeBaselineDy,
        timeScale = timeScale,
        titleX = titleX,
        titleBaseline = cardTop + titleBaselineDy,
        titleScale = titleScale,
        titleBlend = titleBlend,
        timeBlend = timeBlend,
        tileCenterX = tileCenterX,
        tileCenterY = cardTop + input.rowTileCenterY,
        tileGate = ((titleX - tileRight) / (6f * dp)).coerceIn(0f, 1f),
    )
}

/**
 * 飞行内容从哪条线往下裁。列表没滚时不裁（靠顶栏盖住）；第一行滚出去多少，裁线就往类型行下沿靠多少。
 */
internal fun seaClipTop(listTop: Float, scrolled: Float, rowHeight: Float): Float =
    if (scrolled <= 0f || rowHeight <= 0f) 0f else listTop * (scrolled / (rowHeight * 0.5f)).coerceIn(0f, 1f)

/** 第一行以下各行上移的量：展开时占掉第一行的位置，让位时逐渐落回；列表滚过的部分不重复扣。 */
internal fun seaRowShift(rowHeight: Float, gap: Float, scrolled: Float): Float {
    val shift = rowHeight * (1f - gap)
    return if (shift <= 0f) shift else max(0f, shift - scrolled)
}
