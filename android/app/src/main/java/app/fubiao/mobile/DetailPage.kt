package app.fubiao.mobile

import androidx.compose.animation.*
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import org.json.JSONObject

internal fun readingRetryStage(record: JSONObject, legacyAnalysis: Boolean = false): String? {
    val hasSnapshot = record.str("snapshot_id").isNotBlank()
    val stopped = record.str("processing_state") in listOf("failed", "cancelled") ||
        record.str("extraction_state") == "failed"
    return when {
        hasSnapshot && (stopped || legacyAnalysis) -> "analyze"
        record.str("source_url").isNotBlank() &&
            (stopped || (!hasSnapshot && record.objects("paragraphs").isEmpty())) -> "extract"
        else -> null
    }
}

/** 1 正面、0 中性、-1 负面。方向以服务端给的 higher_is_better 为准，旧数据按内置维度推断，未知维度中性。 */
internal fun assessmentTone(dimension: String, level: String, higherIsBetter: Boolean? = null): Int {
    val better = higherIsBetter ?: when (dimension) {
        "knowledge", "credibility" -> true
        "clickbait", "advertorial" -> false
        else -> return 0
    }
    return when (level) {
        "high" -> if (better) 1 else -1
        "low" -> if (better) -1 else 1
        else -> 0
    }
}
