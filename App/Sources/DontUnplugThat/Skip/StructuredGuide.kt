package dont.unplug.that

import com.google.mlkit.genai.prompt.GenerateContentRequest
import com.google.mlkit.genai.prompt.GenerativeModel
import com.google.mlkit.genai.prompt.TypedCandidate.TypedFinishReason
import com.google.mlkit.genai.prompt.generateTypedContentRequest
import com.google.mlkit.genai.schema.annotations.Generable
import com.google.mlkit.genai.schema.annotations.Guide
import org.json.JSONArray
import org.json.JSONObject

@Generable
data class AndroidGuidePayload(
    val title: String,
    val summary: String,
    @Guide(description = "Only visible items; never invent an item to fill the list", minItems = 0, maxItems = 12)
    val items: List<AndroidGuideItem>
) {
    fun toJSON(): String = JSONObject()
        .put("title", title).put("summary", summary)
        .put("items", JSONArray(items.map { it.toJSON() })).toString()
}

@Generable
data class AndroidGuideItem(
    val name: String,
    @Guide(enumValues = ["component", "connection"])
    val kind: String,
    @Guide(description = "Zero-based source photo index", minimum = 0.0, maximum = 2.0)
    val photoIndex: Int,
    @Guide(minimum = 0.0, maximum = 1.0)
    val x: Double,
    @Guide(minimum = 0.0, maximum = 1.0)
    val y: Double,
    val likelyPurpose: String,
    val unpluggingImpact: String,
    @Guide(enumValues = ["observed", "inferred", "unclear"])
    val evidenceLevel: String,
    val uncertaintyNotes: String,
    val safetyWarning: String
) {
    fun toJSON(): JSONObject = JSONObject()
        .put("name", name).put("kind", kind).put("photoIndex", photoIndex)
        .put("x", x).put("y", y).put("likelyPurpose", likelyPurpose)
        .put("unpluggingImpact", unpluggingImpact).put("evidenceLevel", evidenceLevel)
        .put("uncertaintyNotes", uncertaintyNotes).put("safetyWarning", safetyWarning)
}

// Keep this boundary in Kotlin: ML Kit's schema processor reads Kotlin classes.
// Swift still validates the returned contract, including the actual photo count.
@Suppress("DEPRECATION") // This capability API is present in pinned genai-prompt beta4.
suspend fun generateStructuredGuide(model: GenerativeModel, request: GenerateContentRequest): String =
    chooseGuideOutput(
        structuredAvailable = model.isStructuredOutputFeatureAvailable(),
        typed = {
            val response = model.generateContent(generateTypedContentRequest(request, AndroidGuidePayload::class))
            val candidate = response.candidates.firstOrNull()
            if (candidate?.finishReason == TypedFinishReason.STOP) candidate.response else null
        },
        legacy = { model.generateContent(request).candidates.firstOrNull()?.text.orEmpty() }
    )

internal suspend fun chooseGuideOutput(
    structuredAvailable: Boolean,
    typed: suspend () -> AndroidGuidePayload?,
    legacy: suspend () -> String
): String {
    if (structuredAvailable) {
        val payload = typed() ?: error("The model returned an incomplete guide. Try a clearer photo.")
        return payload.toJSON()
    }
    // Unsupported structured output does not mean unsupported photo analysis.
    // Never retry a failed typed inference silently through the less strict path.
    return legacy().takeIf { it.isNotBlank() }
        ?: error("The model returned no guide. Try a clearer photo.")
}
