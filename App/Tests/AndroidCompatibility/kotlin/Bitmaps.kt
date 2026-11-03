// Deliberately no pixel allocation: tests production control flow and ownership,
// not Android's codecs, EXIF behavior, native memory use, or ContentResolver.
package android.graphics
import android.net.Uri
import java.io.ByteArrayOutputStream

object Fixture {
    var width = 16000
    var height = 12500
    var encodingFails = false
    var decodingFails = false
    var scalingFails = false
    val bitmaps = mutableListOf<Bitmap>()
    fun reset() {
        width = 16000; height = 12500
        encodingFails = false; decodingFails = false; scalingFails = false
        bitmaps.clear()
    }
    fun assertReleased() = check(bitmaps.all { it.recycled })
}

class Bitmap(val width: Int, val height: Int) {
    var recycled = false
    init { Fixture.bitmaps.add(this) }
    enum class CompressFormat { JPEG }
    fun recycle() { check(!recycled); recycled = true }
    fun compress(format: CompressFormat, quality: Int, output: ByteArrayOutputStream): Boolean {
        check(!recycled)
        check(format == CompressFormat.JPEG && quality == 82)
        if (Fixture.encodingFails) return false
        output.write(ByteArray(width * height / 8))
        return true
    }
    companion object {
        fun createScaledBitmap(source: Bitmap, width: Int, height: Int, filter: Boolean): Bitmap {
            check(!source.recycled && filter)
            if (Fixture.scalingFails) error("Scaling failed")
            return Bitmap(width, height)
        }
    }
}

class ImageDecoder {
    private var allocation = 0
    private var width = 0
    private var height = 0
    fun setAllocator(value: Int) { allocation = value }
    fun setTargetSize(w: Int, h: Int) { width = w; height = h }
    class Size(val width: Int, val height: Int)
    class Info(val size: Size)
    companion object {
        const val ALLOCATOR_SOFTWARE = 1
        fun createSource(resolver: Any, uri: Uri): Uri = uri
        fun decodeBitmap(source: Uri, listener: (ImageDecoder, Info, Uri) -> Unit): Bitmap {
            if (Fixture.decodingFails) error("Unreadable photo")
            val decoder = ImageDecoder()
            listener(decoder, Info(Size(Fixture.width, Fixture.height)), source)
            check(decoder.allocation == ALLOCATOR_SOFTWARE)
            check(decoder.width in 1..2048 && decoder.height in 1..2048)
            return Bitmap(decoder.width, decoder.height)
        }
    }
}
