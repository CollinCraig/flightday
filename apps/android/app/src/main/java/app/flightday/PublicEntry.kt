package app.flightday

import java.net.URI

/** Deep links select only Home; no query, path, credentials or arbitrary script. */
object PublicEntry {
    fun allowed(value: String?): Boolean = runCatching {
        val uri = URI(value ?: return false)
        uri.scheme == "flightday" && uri.host == "wall" && uri.rawAuthority == "wall" &&
            uri.rawPath in listOf("", "/") && uri.rawQuery == null && uri.rawFragment == null
    }.getOrDefault(false)
}
