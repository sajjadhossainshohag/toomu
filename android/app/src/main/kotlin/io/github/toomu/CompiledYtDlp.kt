package io.github.toomu

import java.io.File

/**
 * yt-dlp with its Python compiled beforehand. The released file holds source only, which Python compiles again
 * on every run (over half of its start-up time). The original stays where it is and runs whenever this copy is
 * missing, belongs to another yt-dlp or Python, or fails to load. Free of Android for JVM unit tests.
 */
class CompiledYtDlp(private val dir: File, private val source: File, private val python: File) {

    /** Named after what it was made from: a new yt-dlp or Python never runs an old copy. */
    val file: File
        get() = File(dir, "yt-dlp-${source.length()}-${source.lastModified()}-${python.length()}.zip")

    private fun refused(f: File) = File(dir, "${f.name}.refused")

    val usable: Boolean get() = YtDlpBinaryFiles.isWhole(file)

    val wanted: Boolean get() = !usable && !refused(file).exists() && YtDlpBinaryFiles.isWhole(source)

    /** This copy doesn't work on this phone: not used or made again until yt-dlp or Python changes. */
    fun refuse() {
        val f = file
        dir.mkdirs()
        refused(f).createNewFile()
        f.delete()
    }

    /** Copies of earlier versions and cut-short ones. Only before the first run: one may be running from them. */
    fun clean() {
        val keep = file
        dir.listFiles()?.filter { it != keep && it != refused(keep) }?.forEach { it.delete() }
    }

    /** [make] writes the copy to the file it is given and says whether it runs; only then is it put in place. */
    fun build(make: (File) -> Boolean): Boolean {
        val target = file
        dir.mkdirs()
        val part = File(dir, "${target.name}.part")
        try {
            if (!make(part) || !YtDlpBinaryFiles.isWhole(part)) {
                refuse()
                return false
            }
            // Replaced by an update meanwhile: the name no longer fits, and nothing will use it.
            return target == file && part.renameTo(target)
        } finally {
            part.delete()
        }
    }

    companion object {
        /** The error text of a run that failed because Python couldn't load yt-dlp itself, not at a site. */
        fun failedToLoad(err: String): Boolean =
            "can't find '__main__' module" in err || "can't open file" in err ||
                "source code cannot contain null bytes" in err || // a damaged zip, read as Python source
                ("Traceback (most recent call last)" in err &&
                    listOf("ModuleNotFoundError", "ImportError", "zipimport", "bad marshal data", "bad magic number", "EOFError", "zlib.error")
                        .any { it in err })
    }
}
