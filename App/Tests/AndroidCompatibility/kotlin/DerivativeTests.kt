package dont.unplug.that
import android.graphics.Fixture
import skip.foundation.Data
import skip.foundation.NSError

// Replaces only the JNI result constructor, not the generated processing function.
internal data class RenderedPhoto(val data: Data, val width: Int, val height: Int)

fun main() {
    Fixture.reset()
    val large = makeAndroidDerivative("content://fixture/200mp", 2048, 5 * 1024 * 1024)
    check(large.width == 2048 && large.height == 1600)
    check(Fixture.bitmaps.size == 1)
    Fixture.assertReleased()

    Fixture.reset()
    val smaller = makeAndroidDerivative("file:///fixture/photo.jpg", 2048, 300000)
    check(smaller.data.count <= 300000 && Fixture.bitmaps.size > 1)
    Fixture.assertReleased()

    Fixture.reset()
    Fixture.encodingFails = true
    val encodeError = runCatching { makeAndroidDerivative("content://fixture/photo", 2048, 5000000) }.exceptionOrNull()
    check(encodeError is NSError && encodeError.code == 3)
    Fixture.assertReleased()

    Fixture.reset()
    val sizeError = runCatching { makeAndroidDerivative("content://fixture/photo", 2048, 1) }.exceptionOrNull()
    check(sizeError is NSError && sizeError.code == 2)
    Fixture.assertReleased()

    Fixture.reset()
    Fixture.scalingFails = true
    check(runCatching { makeAndroidDerivative("content://fixture/photo", 2048, 1) }.isFailure)
    Fixture.assertReleased()

    Fixture.reset()
    Fixture.decodingFails = true
    check(runCatching { makeAndroidDerivative("content://fixture/broken", 2048, 5000000) }.isFailure)
    check(Fixture.bitmaps.isEmpty())

    Fixture.reset()
    Fixture.width = 12500; Fixture.height = 16000
    repeat(3) {
        val portrait = makeAndroidDerivative("content://fixture/portrait", 2048, 5000000)
        check(portrait.width == 1600 && portrait.height == 2048)
        Fixture.assertReleased()
    }
    println("7 generated Kotlin derivative checks passed (Android/Skip test doubles)")
}
