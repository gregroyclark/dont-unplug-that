package dont.unplug.that

import kotlinx.coroutines.runBlocking
import org.json.JSONObject

fun main() = runBlocking {
    val item = AndroidGuideItem("Cable \"A\"", "connection", 1, 0.2, 0.8,
        "Carries a signal", "The signal may stop", "inferred", "Destination hidden\nCheck labels", "")
    val payload = AndroidGuidePayload("Two angles", "A connected setup", listOf(item))
    val encoded = chooseGuideOutput(true, { payload }, { error("Unexpected legacy inference") })
    val parsed = JSONObject(encoded)
    check(parsed.getJSONArray("items").getJSONObject(0).getString("name") == item.name)
    check(parsed.getJSONArray("items").getJSONObject(0).getInt("photoIndex") == 1)
    check(parsed.getJSONArray("items").getJSONObject(0).getString("uncertaintyNotes") == item.uncertaintyNotes)
    val legacy = "{\"title\":\"legacy\"}"
    check(chooseGuideOutput(false, { error("Unexpected typed inference") }, { legacy }) == legacy)
    check(runCatching { chooseGuideOutput(true, { null }, { error("Must not retry invalid typed output") }) }.isFailure)
    check(runCatching { chooseGuideOutput(false, { payload }, { "  " }) }.isFailure)
    println("Structured guide routing and JSON round-trip checks passed")
}
