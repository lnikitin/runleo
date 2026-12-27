package io.github.lnikitin.asterleo.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.util.LruCache
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialExpressiveTheme
import androidx.compose.material3.MotionScheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import io.github.lnikitin.asterleo.R
import io.github.lnikitin.asterleo.core.Database
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.core.bool
import io.github.lnikitin.asterleo.core.string
import java.io.File

/**
 * What a list looks like: a solid color, a light shade, a picture, the user's photo, or plain Material surfaces.
 * @property tint color of the background and the source of all other colors
 */
data class ListTheme(
    val id: String, val name: String, val tint: Color, val light: Color? = null, val picture: Boolean = false,
    val photo: File? = null, val wallpaper: Boolean = false, val plain: Boolean = false, private val palette: String = id,
) {
    /** The background is dark or colorful, so everything that stands right on it is white. */
    val isVivid get() = photo != null || !plain && !wallpaper && light == null
    val hasPicture get() = photo != null || picture && !wallpaper

    fun background(scheme: ColorScheme, dark: Boolean) = when {
        plain || wallpaper -> scheme.surfaceContainer
        light != null -> if (dark) scheme.surfaceContainer else light
        else -> if (dark) lerp(tint, Color.Black, .62f) else tint
    }

    /** Titles that stand right on the background. */
    fun foreground(scheme: ColorScheme, dark: Boolean) = when {
        isVivid -> Color.White
        light != null && !wallpaper -> if (dark) lerp(tint, Color.White, .6f) else tint
        else -> scheme.onSurface
    }

    fun scheme(context: Context, dark: Boolean): ColorScheme =
        if (wallpaper && Build.VERSION.SDK_INT >= 31) { if (dark) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context) }
        else schemeOf(palette, dark)

    companion object {
        private fun picture(id: String, name: String, tint: Long) = ListTheme(id, name, Color(tint), picture = true)
        private fun color(id: String, name: String, tint: Long) = ListTheme(id, name, Color(tint))
        private fun light(id: String, name: String, tint: Long, light: Long) = ListTheme(id, name, Color(tint), Color(light))

        // Keys and colors are the same as in ios/Shared/Themes.swift.
        val all = listOf(
            picture("philippines", "Philippines", 0xFFB4452F),
            picture("uzbekistan", "Uzbekistan", 0xFF0F7280),
            picture("russia", "Russia", 0xFF335F99),
            picture("mountains", "Mountains", 0xFF2A6A8C),
            picture("forest", "Forest", 0xFF26694F),
            picture("autumn", "Autumn", 0xFFA9501C),
            picture("ocean", "Ocean", 0xFF0D658F),
            picture("space", "Space", 0xFF6A3FA3),
            picture("desert", "Desert", 0xFFB03A48),
            picture("city", "Night city", 0xFF434C9C),
            color("teal", "Teal", 0xFF0F766E),
            color("blue", "Blue", 0xFF4A6FB5),
            color("purple", "Purple", 0xFF7A5DA8),
            color("pink", "Pink", 0xFFB34D78),
            color("red", "Red", 0xFFB4483C),
            color("orange", "Orange", 0xFFAF5F21),
            color("green", "Green", 0xFF3F7D46),
            color("grey", "Grey", 0xFF5B6673),
            light("light_teal", "Light teal", 0xFF0B5F58, 0xFFD3EDE9),
            light("light_blue", "Light blue", 0xFF35568F, 0xFFDCE7F8),
            light("light_purple", "Light purple", 0xFF61458D, 0xFFE9E0F6),
            light("light_pink", "Light pink", 0xFF93355E, 0xFFF9DFE9),
            light("light_red", "Light red", 0xFF96352A, 0xFFFADFDA),
            light("light_orange", "Light orange", 0xFF874512, 0xFFFBE5D0),
            light("light_green", "Light green", 0xFF2D6334, 0xFFDDF0DD),
            light("light_grey", "Light grey", 0xFF46505B, 0xFFE4E8EC),
        )
        val byId = all.associateBy { it.id }

        /** Screens that are not lists. */
        val app = ListTheme("", "Default", Color(0xFF0F766E), plain = true, palette = "teal")

        /** The look of a view without a chosen theme. */
        fun standard(view: ViewRef) = when (view) {
            ViewRef.MyDay -> ListTheme("", "Default", Color(0xFF3E6A8A), palette = "myday")
            ViewRef.Important -> byId.getValue("pink").copy(id = "")
            ViewRef.Assigned -> byId.getValue("green").copy(id = "")
            ViewRef.All -> byId.getValue("orange").copy(id = "")
            ViewRef.Completed -> byId.getValue("grey").copy(id = "")
            ViewRef.Planned -> app
            is ViewRef.Of -> byId.getValue("teal").copy(id = "")
        }

        fun photoKey(view: ViewRef) = "photo_${view.listId ?: view.kind}"
        fun wallpaperKey(view: ViewRef) = "wallpaper_${view.listId ?: view.kind}"
    }
}

/** The photo and the colors of the wallpaper stay on this phone; the other themes are the same on all devices. */
fun Database.listTheme(view: ViewRef, files: File): ListTheme {
    // A theme from a newer version of the app looks like the default one here.
    val theme = theme(view)?.let { ListTheme.byId[it] } ?: ListTheme.standard(view)
    val photo = settings[ListTheme.photoKey(view)].string?.let { File(files, it) }?.takeIf { it.exists() }
    return theme.copy(photo = photo, wallpaper = photo == null && settings[ListTheme.wallpaperKey(view)].bool == true)
}

/** The colors of the members of a shared list. White text is readable on them. */
val people = listOf(0xFF0F766E, 0xFF4A6FB5, 0xFF7A5DA8, 0xFFB34D78, 0xFFB4483C, 0xFFAF5F21, 0xFF3F7D46, 0xFF5B6673).map { Color(it) }

private val schemes = HashMap<String, ColorScheme>()

/** The colors in Palettes.kt stand in the order of the parameters here. */
internal fun schemeOf(palette: String, dark: Boolean): ColorScheme = schemes.getOrPut("$palette $dark") {
    val text = palettes.getValue(if (dark) "$palette-dark" else palette)
    var i = 0
    fun next() = Color(0xFF000000 or text.substring(i, i + 6).toLong(16)).also { i += 6 }
    val primary = next()
    val onPrimary = next()
    val primaryContainer = next()
    val onPrimaryContainer = next()
    val inversePrimary = next()
    val secondary = next()
    val onSecondary = next()
    val secondaryContainer = next()
    val onSecondaryContainer = next()
    val tertiary = next()
    val onTertiary = next()
    val tertiaryContainer = next()
    val onTertiaryContainer = next()
    val surface = next()
    val onSurface = next()
    val surfaceVariant = next()
    val onSurfaceVariant = next()
    val inverseSurface = next()
    val inverseOnSurface = next()
    val error = next()
    val onError = next()
    val errorContainer = next()
    val onErrorContainer = next()
    val outline = next()
    val outlineVariant = next()
    val surfaceBright = next()
    val surfaceDim = next()
    val surfaceContainer = next()
    val surfaceContainerHigh = next()
    val surfaceContainerHighest = next()
    val surfaceContainerLow = next()
    val surfaceContainerLowest = next()
    (if (dark) darkColorScheme() else lightColorScheme()).copy(
        primary = primary, onPrimary = onPrimary, primaryContainer = primaryContainer, onPrimaryContainer = onPrimaryContainer,
        inversePrimary = inversePrimary, secondary = secondary, onSecondary = onSecondary, secondaryContainer = secondaryContainer,
        onSecondaryContainer = onSecondaryContainer, tertiary = tertiary, onTertiary = onTertiary, tertiaryContainer = tertiaryContainer,
        onTertiaryContainer = onTertiaryContainer, background = surface, onBackground = onSurface, surface = surface, onSurface = onSurface,
        surfaceVariant = surfaceVariant, onSurfaceVariant = onSurfaceVariant, surfaceTint = primary, inverseSurface = inverseSurface,
        inverseOnSurface = inverseOnSurface, error = error, onError = onError, errorContainer = errorContainer,
        onErrorContainer = onErrorContainer, outline = outline, outlineVariant = outlineVariant, surfaceBright = surfaceBright,
        surfaceDim = surfaceDim, surfaceContainer = surfaceContainer, surfaceContainerHigh = surfaceContainerHigh,
        surfaceContainerHighest = surfaceContainerHighest, surfaceContainerLow = surfaceContainerLow, surfaceContainerLowest = surfaceContainerLowest,
    )
}

private val googleSans = FontFamily(listOf(400, 500, 600, 700).map {
    Font(R.font.google_sans, FontWeight(it), variationSettings = FontVariation.Settings(FontVariation.weight(it)))
})
private val typography = Typography(googleSans)

val LocalListTheme = staticCompositionLocalOf { ListTheme.app }
val LocalDark = staticCompositionLocalOf { false }

/** All colors inside come from [theme]. */
@Composable
fun Themed(theme: ListTheme, dark: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    val context = LocalContext.current
    val scheme = remember(theme, dark) { theme.scheme(context, dark) }
    CompositionLocalProvider(LocalListTheme provides theme, LocalDark provides dark) {
        MaterialExpressiveTheme(colorScheme = scheme, motionScheme = MotionScheme.expressive(), typography = typography, content = content)
    }
}

/** Pictures of the themes and photos of the user, decoded to about the size in which they are shown. */
object Pictures {
    private val cache = object : LruCache<String, Bitmap>(24 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
    }

    fun key(theme: ListTheme, wide: Boolean) = theme.photo?.path ?: "themes/${theme.id}_${if (wide) "wide" else "tall"}.webp"

    /** What has been decoded already, so that a picture does not blink. */
    fun cached(theme: ListTheme, height: Int, wide: Boolean): ImageBitmap? = cache.get("${key(theme, wide)} $height")?.asImageBitmap()

    /** Blocks. [height] is the height on the screen in pixels. */
    fun load(context: Context, theme: ListTheme, height: Int, wide: Boolean, forWidget: Boolean = false): Bitmap? {
        val name = "${key(theme, wide)} $height"
        if (!forWidget) cache.get(name)?.let { return it }
        fun decode(options: BitmapFactory.Options): Bitmap? =
            if (theme.photo != null) BitmapFactory.decodeFile(theme.photo.path, options)
            else context.assets.open(key(theme, wide)).use { BitmapFactory.decodeStream(it, null, options) }
        val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        decode(size)
        var sample = 1
        while (size.outHeight / (sample * 2) >= height) sample *= 2
        val options = BitmapFactory.Options().apply {
            inSampleSize = sample
            // The copy for the screen lives in the memory of the graphics processor only.
            if (!forWidget) inPreferredConfig = Bitmap.Config.HARDWARE
        }
        return decode(options)?.also { if (!forWidget) cache.put(name, it) }
    }
}
