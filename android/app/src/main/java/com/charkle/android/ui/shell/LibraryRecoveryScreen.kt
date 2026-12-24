package com.charkle.android.ui.shell

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import com.charkle.android.core.LibraryOpenState
import com.charkle.android.designsystem.M3Radii

@Composable
internal fun LibraryRecoveryScreen(
    status: LibraryOpenState,
    retry: () -> Unit,
    exit: () -> Unit,
    receivingShare: Boolean = false
) {
    val context = LocalContext.current
    Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Box(Modifier.safeDrawingPadding(), contentAlignment = Alignment.Center) {
            if (status !is LibraryOpenState.Failed) {
                CircularProgressIndicator()
                return@Box
            }
            var expanded by remember(status) { mutableStateOf(false) }
            Column(
                Modifier.widthIn(max = 480.dp).verticalScroll(rememberScrollState()).padding(24.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Text(if (receivingShare) "本地素材库无法打开，暂不可存入" else "无法打开素材库",
                    style = MaterialTheme.typography.headlineSmall)
                Text(status.reason)
                if (!receivingShare) {
                    Surface(shape = M3Radii.LargeShape, color = MaterialTheme.colorScheme.surfaceContainer) {
                        Column(Modifier.fillMaxWidth().padding(16.dp)) {
                            Text("素材库位置", style = MaterialTheme.typography.labelLarge)
                            SelectionContainer { Text(status.libraryPath, fontFamily = FontFamily.Monospace) }
                            TextButton(onClick = { expanded = !expanded }) {
                                Text(if (expanded) "收起技术详情" else "技术详情")
                            }
                            if (expanded) SelectionContainer {
                                Text(status.technicalDetail, fontFamily = FontFamily.Monospace)
                            }
                        }
                    }
                }
                Button(onClick = retry, modifier = Modifier.fillMaxWidth()) { Text("重试") }
                if (!receivingShare) {
                    OutlinedButton(onClick = {
                        val detail = listOf(status.libraryPath, status.reason, status.technicalDetail).joinToString("\n")
                        context.getSystemService(ClipboardManager::class.java)
                            .setPrimaryClip(ClipData.newPlainText("素材库错误", detail))
                    }, modifier = Modifier.fillMaxWidth()) { Text("复制路径与错误信息") }
                }
                TextButton(onClick = exit, modifier = Modifier.fillMaxWidth()) {
                    Text(if (receivingShare) "关闭" else "退出")
                }
            }
        }
    }
}
