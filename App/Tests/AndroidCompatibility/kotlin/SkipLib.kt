// Test doubles for the generated derivative's small Skip runtime surface.
package skip.lib
fun <T> T.sref(): T = this
fun Double(value: Int): Double = value.toDouble()
fun Int(value: Double): Int = value.toInt()
fun max(a: Int, b: Int): Int = kotlin.math.max(a, b)
fun min(a: Int, b: Int): Int = kotlin.math.min(a, b)
fun min(a: Double, b: Double): Double = kotlin.math.min(a, b)
fun <A, B> Tuple2(a: A, b: B): Pair<A, B> = Pair(a, b)
fun <A, B> dictionaryOf(pair: Pair<A, B>): Map<A, B> = mapOf(pair)
