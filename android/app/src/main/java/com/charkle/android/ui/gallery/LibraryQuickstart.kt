package com.charkle.android.ui.gallery

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CloudSync
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.charkle.android.core.enabledBackends
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import com.charkle.android.ui.shell.resolveSyncSummary
import kotlinx.coroutines.delay

@Composable
internal fun LibraryQuickstart(
    state: CharkleUiState,
    store: CharkleAppStore,
    visible: Boolean,
    bottom: Dp,
    pasteLink: () -> Unit,
    openSync: () -> Unit,
    modifier: Modifier = Modifier
) {
    val reduceMotion = LocalCharkleReduceMotion.current
    val enter = if (reduceMotion) fadeIn(tween(150)) else fadeIn(tween(220)) + slideInVertically { it / 24 }
    val exit = if (reduceMotion) fadeOut(tween(150)) else fadeOut(tween(160)) + slideOutVertically { it / 24 }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(20)) { uris ->
        if (uris.isNotEmpty()) store.ingestContentUris(uris)
    }
    var mounted by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { mounted = true }
    AnimatedVisibility(mounted && visible, enter = enter, exit = exit) {
        Box(Modifier.fillMaxSize().padding(bottom = bottom).verticalScroll(rememberScrollState()),
            contentAlignment = Alignment.Center) {
            Column(
                modifier = Modifier.widthIn(max = 440.dp).padding(24.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Text("开始建立你的随身视觉库", style = MaterialTheme.typography.headlineSmall)
                Text("图片、视频、网页链接和文档都能收进来，随时翻找或拼成情绪板。",
                    textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Button(onClick = {
                    picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
                }, enabled = !state.isIngesting, modifier = Modifier.fillMaxWidth()) {
                    Icon(Icons.Rounded.PhotoLibrary, null)
                    Text("从相册添加", Modifier.padding(start = 8.dp))
                }
                OutlinedButton(onClick = pasteLink, modifier = Modifier.fillMaxWidth()) {
                    Icon(Icons.Rounded.Link, null)
                    Text("粘贴链接", Modifier.padding(start = 8.dp))
                }
                OutlinedButton(onClick = openSync, modifier = Modifier.fillMaxWidth()) {
                    Icon(Icons.Rounded.CloudSync, null)
                    Text(if (state.syncConfig.enabledBackends().isEmpty()) "同步桌面素材库" else resolveSyncSummary(state).first,
                        Modifier.padding(start = 8.dp))
                }
                Text("在其他 App 里点分享 → 存到 Charkle", style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    val hint = mounted && state.showLongPressHint && state.assets.isNotEmpty() &&
        state.activeMoodboardId == null && !state.isMultiSelectMode && !state.showPinterestExplore
    LaunchedEffect(hint) {
        if (hint) {
            delay(6000)
            store.markLongPressSeen()
        }
    }
    AnimatedVisibility(hint, modifier = modifier.padding(bottom = bottom), enter = enter, exit = exit) {
        Surface(Modifier.padding(horizontal = 16.dp), shape = M3Radii.LargeShape,
            color = MaterialTheme.colorScheme.inverseSurface, contentColor = MaterialTheme.colorScheme.inverseOnSurface) {
            Row(Modifier.padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("长按素材可以整理、分享或加入情绪板", modifier = Modifier.weight(1f, fill = false),
                    style = MaterialTheme.typography.bodyMedium)
                TextButton(onClick = store::markLongPressSeen) {
                    Text("知道了", color = MaterialTheme.colorScheme.inversePrimary)
                }
            }
        }
    }
}
