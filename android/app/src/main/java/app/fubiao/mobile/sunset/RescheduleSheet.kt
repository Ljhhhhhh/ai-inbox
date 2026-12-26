package app.fubiao.mobile.sunset

import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import app.fubiao.mobile.R
import app.fubiao.mobile.TodoTime
import app.fubiao.mobile.recordZone
import app.fubiao.mobile.rememberNow
import app.fubiao.mobile.active
import app.fubiao.mobile.str
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit

internal data class RescheduleChoice(val label: String, val time: Instant)

internal fun rescheduleChoices(now: Instant, zone: ZoneId): List<RescheduleChoice> {
    val today = now.atZone(zone).toLocalDate()
    return listOf(
        RescheduleChoice("一小时后", now.plus(1, ChronoUnit.HOURS).truncatedTo(ChronoUnit.MINUTES)),
        RescheduleChoice("今晚", today.atTime(20, 0).atZone(zone).toInstant()),
        RescheduleChoice("明早", today.plusDays(1).atTime(9, 0).atZone(zone).toInstant()),
    ).filter { it.time.isAfter(now) }
}

@Composable
internal fun RescheduleSheet(app: AppState, record: JSONObject, close: () -> Unit) {
    val id = record.str("id")
    val zone = recordZone(record)
    val now = rememberNow()
    var saving by remember(id) { mutableStateOf(false) }
    var problem by remember(id) { mutableStateOf("") }
    val choices = remember(now, zone) { rescheduleChoices(now, zone) }
    val exit = { if (!saving) close() }

    fun choose(choice: RescheduleChoice) {
        if (saving) return
        if (!choice.time.isAfter(Instant.now())) {
            problem = "这个时间已经过去了，请换一个时间。"
            return
        }
        saving = true
        problem = ""
        app.scope.launch {
            val change = if (record.active()) TaskChange.Reschedule else TaskChange.Confirm
            val time = choice.time.toString()
            app.changeTask(id, change, time, zone.id).onSuccess { token ->
                close()
                val at = TodoTime.headline(choice.time, Instant.now(), zone)
                app.say("已在本机改为$at") {
                    app.scope.launch {
                        app.undoTask(id, token)
                            .onSuccess { app.say("已撤销") }
                            .onFailure { app.warn(it.message ?: "没能撤销。") }
                    }
                }
                app.offerPrimer(time)
            }.onFailure { error ->
                problem = error.message ?: "没能改时间，请再试一次。"
                saving = false
            }
        }
    }

    TideSheet("改时间", exit, dismissible = !saving) {
        TideGroup {
            choices.forEachIndexed { index, choice ->
                TideRow(choice.label, divider = index != 0, enabled = !saving,
                    trailing = { Num(TodoTime.format(choice.time, zone, "HH:mm"), 15f, color = tones.sub) },
                    act = { choose(choice) })
            }
            TideRow("选别的时间", divider = choices.isNotEmpty(), enabled = !saving, act = {
                if (!saving) {
                    close()
                    app.go("time:$id")
                }
            })
        }
        if (saving) Say("正在保存时间", 13.5f, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = tones.sub)
        if (problem.isNotEmpty()) TideNotice(Tint.Error, R.drawable.sunset_cancel, problem)
    }
}
