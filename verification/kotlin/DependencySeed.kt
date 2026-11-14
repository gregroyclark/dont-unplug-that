// Generic dependency-cache seed only; application source never enters the
// network-enabled image build. KSP must execute to cache its compiler artifacts.
package dependency.seed
import com.google.mlkit.genai.schema.annotations.Generable
@Generable data class Seed(val text: String)
