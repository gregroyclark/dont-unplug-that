package skip.foundation
class Data(val platformValue: ByteArray) { val count get() = platformValue.size }
const val NSLocalizedDescriptionKey = "description"
class NSError(val domain: String, val code: Int, val userInfo: Map<String, String>) : RuntimeException()
class Context { val contentResolver = Any() }
class ProcessInfo {
    val androidContext = Context()
    companion object { val processInfo = ProcessInfo() }
}
