package io.github.lnikitin.asterleo.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import io.github.lnikitin.asterleo.Model
import io.github.lnikitin.asterleo.core.ViewRef
import io.github.lnikitin.asterleo.tr

/** The settings of a widget with one list. */
@Composable
fun WidgetListScreen(model: Model, choose: (String) -> Unit) = CompositionLocalProvider(LocalModel provides model) {
    Themed(ListTheme.app) {
        SystemBars(ListTheme.app)
        val scheme = MaterialTheme.colorScheme
        val lists = model.db.lists
        LazyColumn(Modifier.fillMaxSize().background(scheme.surfaceContainer), contentPadding = PaddingValues(16.dp, topSpace(false) + 24.dp, 16.dp, 40.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            item { Text(tr("List"), Modifier.padding(start = 8.dp, bottom = 16.dp), scheme.onSurface, style = Type.Title) }
            itemsIndexed(lists) { i, l ->
                val theme = model.db.listTheme(ViewRef.Of(l.id), LocalContext.current.filesDir)
                Row(
                    Modifier.fillMaxWidth().clip(segment(i, lists.size)).background(scheme.surfaceBright).clickable { choose(l.id) }.heightIn(min = 72.dp).padding(horizontal = 16.dp),
                    Arrangement.spacedBy(16.dp), Alignment.CenterVertically,
                ) {
                    ThemeSample(theme, Modifier.size(48.dp).clip(themeShape(theme)))
                    Text(l.shownTitle, style = Type.Strong, color = scheme.onSurface)
                }
            }
        }
    }
}
