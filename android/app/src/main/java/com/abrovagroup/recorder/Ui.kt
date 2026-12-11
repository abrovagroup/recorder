package com.abrovagroup.recorder

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.view.HapticFeedbackConstants
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.expandVertically
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.FastForward
import androidx.compose.material.icons.filled.FastRewind
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.StarBorder
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.delay
import java.io.File

private val tabular = TextStyle(fontFeatureSettings = "tnum")

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MainScreen(app: RecorderApp) {
    val context = LocalContext.current
    val view = LocalView.current
    val recordings by app.library.items.collectAsStateWithLifecycle()
    val rec by app.recorder.ui.collectAsStateWithLifecycle()
    val sync by app.sync.state.collectAsStateWithLifecycle()
    val play by app.player.state.collectAsStateWithLifecycle()

    var query by rememberSaveable { mutableStateOf("") }
    var searching by rememberSaveable { mutableStateOf(false) }
    var filterId by rememberSaveable { mutableStateOf<String?>(null) }
    val filterMark = Mark.entries.firstOrNull { it.id == filterId }
    var opened by rememberSaveable { mutableStateOf<String?>(null) }
    var renaming by remember { mutableStateOf<Recording?>(null) }
    var deleting by remember { mutableStateOf<Recording?>(null) }
    var confirmDiscard by remember { mutableStateOf(false) }
    var micDenied by remember { mutableStateOf(false) }
    var afterPermission by remember { mutableStateOf<(() -> Unit)?>(null) }

    val permissions = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { result ->
        if (result[Manifest.permission.RECORD_AUDIO] == true) afterPermission?.invoke() else micDenied = true
        afterPermission = null
    }

    fun withMic(action: () -> Unit) {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            action()
        } else {
            afterPermission = action
            val wanted = mutableListOf(Manifest.permission.RECORD_AUDIO)
            if (Build.VERSION.SDK_INT >= 33) wanted += Manifest.permission.POST_NOTIFICATIONS
            permissions.launch(wanted.toTypedArray())
        }
    }

    val toggle = {
        if (rec.state != RecorderEngine.State.RECORDING) app.player.stop()
        view.performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
        withMic { app.recorder.toggle() }
    }
    val append = { r: Recording ->
        app.player.stop()
        withMic { app.recorder.start(appendTo = r) }
        Unit
    }
    val requestDelete: (Recording) -> Unit = { r ->
        if (r.isOnMac) {
            delete(app, r)
        } else {
            deleting = r
        }
    }

    val shown = recordings.filter { r ->
        (filterMark == null || filterMark in r.marks) &&
            (query.isBlank() || listOf(r.title ?: "", Fmt.day(r.created), Fmt.time(r.created), r.notes).joinToString(" ")
                .contains(query.trim(), ignoreCase = true))
    }
    val pending = recordings.filter { it.needsSync }

    Scaffold(
        containerColor = Palette.background,
        topBar = {
            TopBar(
                title = filterMark?.label ?: "Nápady",
                searching = searching,
                query = query,
                onQuery = { query = it },
                onSearch = { searching = true },
                onCloseSearch = { searching = false; query = "" },
                filter = filterMark,
                onFilter = { filterId = it?.id },
                canSend = pending.isNotEmpty() && sync.link != SyncEngine.Link.NOT_CONFIGURED,
                onSend = { app.sync.kick() },
            )
        },
        bottomBar = {
            RecorderPanel(
                rec = rec,
                appendingTitle = rec.appendingTo?.let { id -> recordings.firstOrNull { it.id == id }?.displayTitle },
                status = statusLine(sync, pending),
                onToggle = toggle,
                onSave = {
                    view.performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
                    app.recorder.finish()
                },
                onDiscard = { confirmDiscard = true },
                onRetry = { app.sync.kick() },
                onDismissNotice = { app.recorder.dismissNotice() },
            )
        },
    ) { padding ->
        RecordingList(
            items = shown,
            empty = when {
                query.isNotBlank() -> "Nic nenalezeno"
                filterMark != null -> "Žádné nápady s touto značkou"
                else -> "Zatím žádné nápady"
            },
            play = play,
            sync = sync,
            playBlocked = rec.state == RecorderEngine.State.RECORDING || rec.state == RecorderEngine.State.SAVING,
            recorderBusy = rec.active,
            padding = padding,
            onPlay = { r -> app.player.toggle(r.id, app.library.audio(r.id)) },
            onOpen = { r -> opened = r.id },
            onRename = { r -> renaming = r },
            onAppend = append,
            onToggleMark = { r, mark -> app.library.toggleMark(r.id, mark); app.sync.kick() },
            onShare = { r -> share(context, app, r) },
            onDelete = requestDelete,
        )
    }

    val openedRecording = opened?.let { id -> recordings.firstOrNull { it.id == id } }
    LaunchedEffect(opened, openedRecording == null) {
        if (opened != null && openedRecording == null) opened = null   // smazaná
    }
    if (openedRecording != null) {
        ModalBottomSheet(
            onDismissRequest = { opened = null },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = Palette.surface,
        ) {
            Detail(
                recording = openedRecording,
                play = play,
                sync = sync,
                playBlocked = rec.state == RecorderEngine.State.RECORDING || rec.state == RecorderEngine.State.SAVING,
                recorderBusy = rec.active,
                onRename = { title ->
                    if (title.cleanTitle() != openedRecording.title) {
                        app.library.rename(openedRecording.id, title)
                        app.sync.kick()
                    }
                },
                onPlay = { app.player.toggle(openedRecording.id, app.library.audio(openedRecording.id)) },
                onSeek = { app.player.seek(it) },
                onSkip = { app.player.skip(it) },
                onRate = { app.player.cycleRate() },
                onAppend = { opened = null; append(openedRecording) },
                onShare = { share(context, app, openedRecording) },
                onToggleMark = { mark -> app.library.toggleMark(openedRecording.id, mark); app.sync.kick() },
                onNotes = { text, send ->
                    if (text != null && app.library[openedRecording.id]?.notes != text) app.library.setNotes(openedRecording.id, text)
                    if (send) app.sync.kick()
                },
                onDelete = { requestDelete(openedRecording) },
            )
        }
    }

    renaming?.let { r ->
        var draft by remember(r.id) { mutableStateOf(r.title ?: "") }
        AlertDialog(
            onDismissRequest = { renaming = null },
            containerColor = Palette.surface,
            title = { Text("Přejmenovat") },
            text = {
                OutlinedTextField(value = draft, onValueChange = { draft = it }, singleLine = true, placeholder = { Text(Fmt.time(r.created)) })
            },
            confirmButton = {
                TextButton(onClick = {
                    app.library.rename(r.id, draft)
                    app.sync.kick()
                    renaming = null
                }) { Text("Uložit") }
            },
            dismissButton = { TextButton(onClick = { renaming = null }) { Text("Zrušit") } },
        )
    }

    deleting?.let { r ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            containerColor = Palette.surface,
            title = { Text("Nahrávka ještě není na Macu") },
            text = { Text("Když ji teď smažeš, nebude ani v telefonu, ani na Macu.") },
            confirmButton = {
                TextButton(onClick = { delete(app, r); deleting = null }) { Text("Smazat", color = Palette.record) }
            },
            dismissButton = { TextButton(onClick = { deleting = null }) { Text("Nechat") } },
        )
    }

    if (confirmDiscard) {
        AlertDialog(
            onDismissRequest = { confirmDiscard = false },
            containerColor = Palette.surface,
            title = { Text(if (rec.appendingTo == null) "Zahodit tuhle nahrávku?" else "Zahodit, co jsi donahrál?") },
            confirmButton = {
                TextButton(onClick = { app.recorder.discard(); confirmDiscard = false }) { Text("Zahodit", color = Palette.record) }
            },
            dismissButton = { TextButton(onClick = { confirmDiscard = false }) { Text("Nechat") } },
        )
    }

    if (micDenied) {
        AlertDialog(
            onDismissRequest = { micDenied = false },
            containerColor = Palette.surface,
            title = { Text("Recorder nemá přístup k mikrofonu") },
            text = { Text("Povol ho v nastavení aplikace → Oprávnění → Mikrofon.") },
            confirmButton = {
                TextButton(onClick = {
                    micDenied = false
                    context.startActivity(
                        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
                    )
                }) { Text("Otevřít nastavení") }
            },
            dismissButton = { TextButton(onClick = { micDenied = false }) { Text("Zavřít") } },
        )
    }
}

private fun delete(app: RecorderApp, r: Recording) {
    if (app.player.state.value.currentId == r.id) app.player.stop()
    app.library.delete(r.id)
    app.sync.kick()
}

/** Pošle kopii s čitelným jménem (název nebo čas) přes systémové sdílení. */
private fun share(context: Context, app: RecorderApp, r: Recording) {
    val dir = File(context.cacheDir, "share").apply { mkdirs() }
    dir.listFiles()?.forEach { it.delete() }
    val name = r.displayTitle.replace(Regex("[/\\\\:]"), " ").trim().take(100).ifEmpty { "Nápad" }
    val copy = File(dir, "$name.m4a")
    app.library.audio(r.id).copyTo(copy, overwrite = true)
    val uri = FileProvider.getUriForFile(context, "com.abrovagroup.recorder.files", copy)
    val send = Intent(Intent.ACTION_SEND).setType("audio/mp4").putExtra(Intent.EXTRA_STREAM, uri)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(send, null))
}

/** Jedna věta o odesílání na Mac, jen když něco čeká nebo nejde. Když je všechno na Macu, nic. */
private fun statusLine(sync: SyncEngine.State, pending: List<Recording>): Pair<String, Boolean>? = when (sync.link) {
    SyncEngine.Link.NOT_CONFIGURED -> "Není propojeno s Macem, nahrávky zůstávají v telefonu." to false
    SyncEngine.Link.WRONG_CERTIFICATE -> "Mac má jiný certifikát. Propoj aplikaci znovu odkazem z Macu." to true
    SyncEngine.Link.UNAUTHORIZED -> "Mac nepřijal klíč. Propoj aplikaci znovu odkazem z Macu." to true
    else -> {
        val failure = pending.firstNotNullOfOrNull { sync.failures[it.id] }
        when {
            failure != null -> "Mac nahrávku odmítl: $failure" to true
            pending.isNotEmpty() -> (if (sync.progress.isNotEmpty()) "Posílám na Mac…" else Fmt.waiting(pending.size)) to false
            else -> null
        }
    }
}

// MARK: Horní lišta

@Composable
private fun TopBar(
    title: String,
    searching: Boolean,
    query: String,
    onQuery: (String) -> Unit,
    onSearch: () -> Unit,
    onCloseSearch: () -> Unit,
    filter: Mark?,
    onFilter: (Mark?) -> Unit,
    canSend: Boolean,
    onSend: () -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    Row(
        Modifier
            .fillMaxWidth()
            .background(Palette.background)
            .statusBarsPadding()
            .padding(start = 20.dp, end = 8.dp, top = 8.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (searching) {
            BasicTextField(
                value = query,
                onValueChange = onQuery,
                singleLine = true,
                textStyle = TextStyle(color = Palette.text, fontSize = 20.sp),
                cursorBrush = SolidColor(Palette.text),
                modifier = Modifier.weight(1f).padding(vertical = 10.dp),
                decorationBox = { inner ->
                    if (query.isEmpty()) Text("Hledat v názvech", color = Palette.tertiary, fontSize = 20.sp)
                    inner()
                },
            )
            IconButton(onClick = onCloseSearch) { Icon(Icons.Filled.Close, "Zavřít hledání", tint = Palette.text) }
        } else {
            Text(title, color = Palette.text, fontSize = 30.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            IconButton(onClick = onSearch) { Icon(Icons.Filled.Search, "Hledat", tint = Palette.text) }
            Box {
                IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreVert, "Možnosti", tint = Palette.text) }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, containerColor = Palette.raised) {
                    DropdownMenuItem(
                        text = { Text("Všechny") },
                        trailingIcon = { if (filter == null) Icon(Icons.Filled.Check, null) },
                        onClick = { onFilter(null); menu = false },
                    )
                    Mark.entries.forEach { mark ->
                        DropdownMenuItem(
                            text = { Text(mark.label) },
                            leadingIcon = { MarkIcon(mark, 16.dp) },
                            trailingIcon = { if (filter == mark) Icon(Icons.Filled.Check, null) },
                            onClick = { onFilter(mark); menu = false },
                        )
                    }
                    if (canSend) {
                        HorizontalDivider(color = Palette.hairline)
                        DropdownMenuItem(
                            text = { Text("Poslat na Mac") },
                            leadingIcon = { Icon(Icons.Filled.ArrowUpward, null) },
                            onClick = { onSend(); menu = false },
                        )
                    }
                }
            }
        }
    }
}

// MARK: Seznam

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun RecordingList(
    items: List<Recording>,
    empty: String,
    play: Player.State,
    sync: SyncEngine.State,
    playBlocked: Boolean,
    recorderBusy: Boolean,
    padding: PaddingValues,
    onPlay: (Recording) -> Unit,
    onOpen: (Recording) -> Unit,
    onRename: (Recording) -> Unit,
    onAppend: (Recording) -> Unit,
    onToggleMark: (Recording, Mark) -> Unit,
    onShare: (Recording) -> Unit,
    onDelete: (Recording) -> Unit,
) {
    if (items.isEmpty()) {
        Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) {
            Text(empty, color = Palette.tertiary)
        }
        return
    }
    val groups = items.groupBy { Fmt.day(it.created) }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = padding) {
        groups.forEach { (day, list) ->
            stickyHeader(key = "day-$day") {
                Text(
                    day,
                    color = Palette.secondary,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.fillMaxWidth().background(Palette.background).padding(horizontal = 20.dp, vertical = 6.dp),
                )
            }
            items(list, key = { it.id }) { r ->
                RecordingRow(
                    r = r,
                    play = play,
                    uploading = sync.progress[r.id],
                    failed = sync.failures.containsKey(r.id),
                    playBlocked = playBlocked,
                    recorderBusy = recorderBusy,
                    onPlay = { onPlay(r) },
                    onOpen = { onOpen(r) },
                    onRename = { onRename(r) },
                    onAppend = { onAppend(r) },
                    onToggleMark = { mark -> onToggleMark(r, mark) },
                    onShare = { onShare(r) },
                    onDelete = { onDelete(r) },
                )
                HorizontalDivider(color = Palette.hairline, modifier = Modifier.padding(start = 72.dp))
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun RecordingRow(
    r: Recording,
    play: Player.State,
    uploading: Double?,
    failed: Boolean,
    playBlocked: Boolean,
    recorderBusy: Boolean,
    onPlay: () -> Unit,
    onOpen: () -> Unit,
    onRename: () -> Unit,
    onAppend: () -> Unit,
    onToggleMark: (Mark) -> Unit,
    onShare: () -> Unit,
    onDelete: () -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    val current = play.currentId == r.id
    Box {
        Column(
            Modifier
                .fillMaxWidth()
                .combinedClickable(onClick = onOpen, onLongClick = { menu = true })
                .padding(horizontal = 20.dp, vertical = 10.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(
                    Modifier
                        .size(38.dp)
                        .background(Palette.raised, CircleShape)
                        .clickable(enabled = !playBlocked, onClick = onPlay)
                        .semantics { contentDescription = if (current && play.playing) "Pozastavit přehrávání" else "Přehrát" },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        if (current && play.playing) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                        null,
                        tint = Palette.text.copy(alpha = if (playBlocked) 0.4f else 1f),
                        modifier = Modifier.size(20.dp),
                    )
                }
                Spacer(Modifier.width(14.dp))
                Column(Modifier.weight(1f)) {
                    Text(r.displayTitle, color = Palette.text, fontSize = 17.sp, fontWeight = FontWeight.Medium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(
                        if (r.title == null) Fmt.duration(r.duration) else "${Fmt.time(r.created)} · ${Fmt.duration(r.duration)}",
                        color = Palette.secondary,
                        fontSize = 15.sp,
                        style = tabular,
                    )
                    r.notesPreview?.let {
                        Text(it, color = Palette.tertiary, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
                if (r.marks.isNotEmpty()) {
                    Spacer(Modifier.width(8.dp))
                    MarkRow(r.marks)
                    Spacer(Modifier.width(8.dp))
                }
                SyncMark(r, uploading, failed)
            }
            if (current) {
                LinearProgressIndicator(
                    progress = { if (play.duration > 0) (play.position / play.duration).toFloat() else 0f },
                    color = Palette.text,
                    trackColor = Palette.hairline,
                    modifier = Modifier.fillMaxWidth().padding(start = 52.dp, top = 10.dp),
                )
            }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, containerColor = Palette.raised) {
            MarkPicker(r.marks, onToggleMark)
            HorizontalDivider(color = Palette.hairline, modifier = Modifier.padding(vertical = 4.dp))
            DropdownMenuItem(text = { Text("Přejmenovat") }, leadingIcon = { Icon(Icons.Filled.Edit, null) }, onClick = { menu = false; onRename() })
            DropdownMenuItem(text = { Text("Donahrát") }, leadingIcon = { Icon(Icons.Filled.Mic, null) }, enabled = !recorderBusy, onClick = { menu = false; onAppend() })
            DropdownMenuItem(text = { Text("Sdílet") }, leadingIcon = { Icon(Icons.Filled.Share, null) }, onClick = { menu = false; onShare() })
            DropdownMenuItem(
                text = { Text("Smazat z telefonu", color = Palette.record) },
                leadingIcon = { Icon(Icons.Filled.Delete, null, tint = Palette.record) },
                onClick = { menu = false; onDelete() },
            )
        }
    }
}

/** Na Macu = nic. Jinak malá šipka nahoru, při odesílání kroužek s průběhem. */
@Composable
private fun SyncMark(r: Recording, uploading: Double?, failed: Boolean) {
    when {
        uploading != null -> CircularProgressIndicator(
            progress = { uploading.toFloat().coerceAtLeast(0.04f) },
            color = Palette.secondary,
            trackColor = Palette.hairline,
            strokeWidth = 2.dp,
            modifier = Modifier.size(14.dp).semantics { contentDescription = "Posílá se na Mac" },
        )
        r.needsSync -> Icon(
            Icons.Filled.ArrowUpward,
            "Čeká na Mac",
            tint = if (failed) Palette.waiting else Palette.tertiary,
            modifier = Modifier.size(16.dp),
        )
    }
}

// MARK: Detail nahrávky

@Composable
private fun Detail(
    recording: Recording,
    play: Player.State,
    sync: SyncEngine.State,
    playBlocked: Boolean,
    recorderBusy: Boolean,
    onRename: (String) -> Unit,
    onPlay: () -> Unit,
    onSeek: (Double) -> Unit,
    onSkip: (Double) -> Unit,
    onRate: () -> Unit,
    onAppend: () -> Unit,
    onShare: () -> Unit,
    onToggleMark: (Mark) -> Unit,
    /** Text (null = beze změny) a jestli to hned poslat na Mac. */
    onNotes: (String?, Boolean) -> Unit,
    onDelete: () -> Unit,
) {
    var title by remember(recording.id) { mutableStateOf(recording.title ?: "") }
    var notes by remember(recording.id) { mutableStateOf(recording.notes) }
    // Hodnoty při otevření (nebo po změně z druhého telefonu); uloží se jen to, co tu někdo upravil.
    var shownTitle by remember(recording.id) { mutableStateOf(title) }
    var shownNotes by remember(recording.id) { mutableStateOf(notes) }
    var editingTitle by remember { mutableStateOf(false) }
    fun saveTitle() {
        if (title != shownTitle) {
            shownTitle = title
            onRename(title)
        }
    }
    fun saveNotes(send: Boolean) {
        if (notes != shownNotes) {
            shownNotes = notes
            onNotes(notes, send)
        } else if (send) {
            onNotes(null, true)
        }
    }
    // Změna z druhého telefonu, když se tady zrovna nepíše.
    LaunchedEffect(recording.title) {
        if (!editingTitle && title == shownTitle) {
            title = recording.title ?: ""
            shownTitle = title
        }
    }
    var writing by remember { mutableStateOf(false) }
    LaunchedEffect(recording.notes) {
        if (!writing && notes == shownNotes) {
            notes = recording.notes
            shownNotes = notes
        }
    }
    var picking by remember { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    val current = play.currentId == recording.id
    val position = if (current) play.position else 0.0
    val duration = if (current) play.duration else recording.duration

    // Název a poznámky se uloží (a pošlou na Mac), když se detail zavře.
    DisposableEffect(recording.id) {
        onDispose {
            saveTitle()
            saveNotes(send = true)
        }
    }
    // Při psaní se poznámky ukládají průběžně, na Mac se pošlou, až psaní skončí.
    LaunchedEffect(notes) {
        delay(1000)
        saveNotes(send = false)
    }

    Column(
        Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .imePadding()
            .padding(horizontal = 24.dp)
            .padding(bottom = 24.dp)
            .navigationBarsPadding()
    ) {
        BasicTextField(
            value = title,
            onValueChange = { title = it },
            singleLine = true,
            textStyle = TextStyle(color = Palette.text, fontSize = 24.sp, fontWeight = FontWeight.SemiBold),
            cursorBrush = SolidColor(Palette.text),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
            keyboardActions = KeyboardActions(onDone = { saveTitle() }),
            modifier = Modifier.fillMaxWidth().onFocusChanged { state ->
                if (editingTitle && !state.isFocused) saveTitle()
                editingTitle = state.isFocused
            },
            decorationBox = { inner ->
                if (title.isEmpty()) Text(Fmt.time(recording.created), color = Palette.tertiary, fontSize = 24.sp, fontWeight = FontWeight.SemiBold)
                inner()
            },
        )
        Row(Modifier.padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(
                "${Fmt.full(recording.created)} · ${Fmt.duration(recording.duration)}",
                color = Palette.secondary,
                fontSize = 15.sp,
                style = tabular,
            )
            if (recording.marks.isNotEmpty()) {
                Spacer(Modifier.width(8.dp))
                MarkRow(recording.marks, 13.dp)
            }
        }

        Spacer(Modifier.height(24.dp))
        Slider(
            value = position.toFloat(),
            onValueChange = { onSeek(it.toDouble()) },
            valueRange = 0f..duration.toFloat().coerceAtLeast(0.1f),
            enabled = current,
            colors = SliderDefaults.colors(
                thumbColor = Palette.text,
                activeTrackColor = Palette.text,
                inactiveTrackColor = Palette.raised,
                disabledThumbColor = Palette.secondary,
                disabledActiveTrackColor = Palette.secondary,
                disabledInactiveTrackColor = Palette.raised,
            ),
        )
        Row(Modifier.fillMaxWidth()) {
            Text(Fmt.duration(position), color = Palette.tertiary, fontSize = 12.sp, style = tabular)
            Spacer(Modifier.weight(1f))
            Text("-" + Fmt.duration((duration - position).coerceAtLeast(0.0)), color = Palette.tertiary, fontSize = 12.sp, style = tabular)
        }
        Spacer(Modifier.height(16.dp))
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier
                    .width(56.dp)
                    .height(34.dp)
                    .background(Palette.raised, RoundedCornerShape(17.dp))
                    .clickable(onClick = onRate)
                    .semantics { contentDescription = "Rychlost ${Fmt.rate(play.rate)}" },
                contentAlignment = Alignment.Center,
            ) {
                Text(Fmt.rate(play.rate), color = Palette.text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, style = tabular)
            }
            Spacer(Modifier.weight(1f))
            IconButton(onClick = { onSkip(-15.0) }, enabled = current) {
                Icon(Icons.Filled.FastRewind, "O 15 sekund zpět", tint = Palette.text.copy(alpha = if (current) 1f else 0.4f))
            }
            Spacer(Modifier.width(16.dp))
            Box(
                Modifier
                    .size(64.dp)
                    .background(Palette.text.copy(alpha = if (playBlocked) 0.4f else 1f), CircleShape)
                    .clickable(enabled = !playBlocked, onClick = onPlay),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    if (current && play.playing) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                    if (current && play.playing) "Pozastavit" else "Přehrát",
                    tint = Palette.background,
                    modifier = Modifier.size(32.dp),
                )
            }
            Spacer(Modifier.width(16.dp))
            IconButton(onClick = { onSkip(15.0) }, enabled = current) {
                Icon(Icons.Filled.FastForward, "O 15 sekund dopředu", tint = Palette.text.copy(alpha = if (current) 1f else 0.4f))
            }
            Spacer(Modifier.weight(1f))
            Spacer(Modifier.width(56.dp))
        }

        Spacer(Modifier.height(28.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            DetailAction("Donahrát", Icons.Filled.Mic, enabled = !recorderBusy, onClick = onAppend)
            DetailAction("Sdílet", Icons.Filled.Share, onClick = onShare)
            Box {
                DetailAction(if (recording.marks.isEmpty()) "Označit" else "Označeno", onClick = { picking = true }) {
                    val first = recording.marks.firstOrNull()
                    if (first != null) MarkIcon(first, 17.dp) else Icon(Icons.Outlined.StarBorder, null, tint = Palette.text, modifier = Modifier.size(22.dp))
                }
                DropdownMenu(expanded = picking, onDismissRequest = { picking = false }, containerColor = Palette.raised) {
                    MarkPicker(recording.marks, onToggleMark)
                }
            }
            DetailAction("Smazat", Icons.Filled.Delete, onClick = onDelete)
        }

        // Volné místo na text jako v Poznámkách: klepnutí kamkoli pod tlačítka začne psát.
        Row(Modifier.fillMaxWidth().padding(top = 18.dp).height(30.dp), verticalAlignment = Alignment.CenterVertically) {
            HorizontalDivider(color = Palette.hairline, modifier = Modifier.weight(1f))
            if (writing) {
                Text(
                    "Hotovo",
                    color = Palette.text,
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(start = 12.dp).clickable { focus.clearFocus() },
                )
            }
        }
        BasicTextField(
            value = notes,
            onValueChange = { notes = it },
            textStyle = TextStyle(color = Palette.text, fontSize = 17.sp, lineHeight = 24.sp),
            cursorBrush = SolidColor(Palette.text),
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 160.dp)
                .padding(top = 8.dp)
                .onFocusChanged { state ->
                    if (writing && !state.isFocused) saveNotes(send = true)
                    writing = state.isFocused
                },
            decorationBox = { inner ->
                Box {
                    if (notes.isEmpty()) Text("Poznámky", color = Palette.tertiary, fontSize = 17.sp)
                    inner()
                }
            },
        )

        val line = macLine(recording, sync)
        if (line.isNotEmpty()) {
            Text(line, color = Palette.tertiary, fontSize = 13.sp, modifier = Modifier.padding(top = 20.dp))
        }
    }
}

private fun macLine(r: Recording, sync: SyncEngine.State): String {
    sync.failures[r.id]?.takeIf { r.needsSync }?.let { return "Mac ji odmítl: $it" }
    if (r.needsUpload) return if (r.uploadedSha == null) "Ještě není na Macu." else "Donahraná verze ještě není na Macu."
    val name = r.remoteName ?: return ""
    return if (r.needsMetaSync) "Na Macu jako $name, změny se pošlou." else "Na Macu v Dokumentech → Recorder jako $name"
}

@Composable
private fun DetailAction(label: String, icon: ImageVector, enabled: Boolean = true, onClick: () -> Unit) {
    DetailAction(label, enabled, onClick) {
        Icon(icon, null, tint = Palette.text.copy(alpha = if (enabled) 1f else 0.4f), modifier = Modifier.size(22.dp))
    }
}

@Composable
private fun DetailAction(label: String, enabled: Boolean = true, onClick: () -> Unit, icon: @Composable () -> Unit) {
    Column(
        Modifier.widthIn(min = 64.dp).clickable(enabled = enabled, onClick = onClick),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(Modifier.size(52.dp).background(Palette.raised, CircleShape), contentAlignment = Alignment.Center) {
            icon()
        }
        Text(label, color = Palette.secondary, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
    }
}

// MARK: Nahrávání

@Composable
private fun RecorderPanel(
    rec: RecorderEngine.Ui,
    appendingTitle: String?,
    status: Pair<String, Boolean>?,
    onToggle: () -> Unit,
    onSave: () -> Unit,
    onDiscard: () -> Unit,
    onRetry: () -> Unit,
    onDismissNotice: () -> Unit,
) {
    val recording = rec.state == RecorderEngine.State.RECORDING
    Column(
        Modifier
            .fillMaxWidth()
            .background(Palette.surface, RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp))
            .navigationBarsPadding()
            .padding(horizontal = 24.dp)
            .padding(top = 20.dp, bottom = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        AnimatedVisibility(rec.active, enter = fadeIn() + expandVertically(), exit = fadeOut() + shrinkVertically()) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(bottom = 18.dp)) {
                if (appendingTitle != null) {
                    Text("Donahrávání k $appendingTitle", color = Palette.secondary, fontSize = 13.sp, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(bottom = 10.dp))
                }
                LevelMeter(rec.levels, live = recording, modifier = Modifier.fillMaxWidth().height(40.dp))
                Spacer(Modifier.height(12.dp))
                Text(
                    Fmt.duration(rec.elapsed),
                    color = if (recording) Palette.text else Palette.secondary,
                    fontSize = 52.sp,
                    fontWeight = FontWeight.Light,
                    style = tabular,
                )
                Text(
                    when (rec.state) {
                        RecorderEngine.State.PAUSED -> "Pozastaveno"
                        RecorderEngine.State.SAVING -> "Ukládám…"
                        else -> " "
                    },
                    color = Palette.secondary,
                    fontSize = 15.sp,
                )
            }
        }

        val notice = rec.notice
        if (notice != null) {
            LaunchedEffect(notice) {
                delay(8000)
                onDismissNotice()
            }
            Text(notice, color = Palette.secondary, fontSize = 13.sp, textAlign = TextAlign.Center,
                modifier = Modifier.padding(horizontal = 8.dp).padding(bottom = 16.dp).clickable(onClick = onDismissNotice))
        } else if (!rec.active && status != null) {
            Text(status.first, color = if (status.second) Palette.waiting else Palette.tertiary, fontSize = 13.sp, textAlign = TextAlign.Center,
                modifier = Modifier.padding(horizontal = 8.dp).padding(bottom = 16.dp).clickable(onClick = onRetry))
        }

        Row(
            Modifier.fillMaxWidth().padding(horizontal = 12.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            SideButton("Zahodit", Icons.Filled.Delete, visible = rec.active, enabled = rec.state != RecorderEngine.State.SAVING, onClick = onDiscard)
            RecordButton(rec.state, onToggle)
            SideButton("Uložit", Icons.Filled.Check, visible = rec.active, enabled = rec.state != RecorderEngine.State.SAVING, prominent = true, onClick = onSave)
        }
    }
}

/** Velké kulaté tlačítko: začít, pozastavit, pokračovat. */
@Composable
private fun RecordButton(state: RecorderEngine.State, onClick: () -> Unit) {
    val label = when (state) {
        RecorderEngine.State.IDLE -> "Začít nahrávat"
        RecorderEngine.State.RECORDING -> "Pozastavit"
        RecorderEngine.State.PAUSED -> "Pokračovat v nahrávání"
        RecorderEngine.State.SAVING -> "Ukládám"
    }
    Box(
        Modifier
            .size(104.dp)
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                enabled = state != RecorderEngine.State.SAVING,
                onClick = onClick,
            )
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.size(96.dp)) {
            val stroke = 4.dp.toPx()
            drawCircle(Palette.text.copy(alpha = 0.92f), radius = size.minDimension / 2 - stroke / 2, style = Stroke(stroke))
            drawCircle(Palette.record, radius = size.minDimension / 2 - 8.dp.toPx())
            if (state == RecorderEngine.State.RECORDING) {
                val w = 8.dp.toPx()
                val h = 28.dp.toPx()
                val gap = 9.dp.toPx()
                val top = (size.height - h) / 2
                val left = (size.width - 2 * w - gap) / 2
                drawRoundRect(Color.White, Offset(left, top), Size(w, h), CornerRadius(w / 2))
                drawRoundRect(Color.White, Offset(left + w + gap, top), Size(w, h), CornerRadius(w / 2))
            }
        }
        if (state == RecorderEngine.State.SAVING) {
            CircularProgressIndicator(color = Color.White, strokeWidth = 3.dp, modifier = Modifier.size(32.dp))
        }
    }
}

@Composable
private fun SideButton(label: String, icon: ImageVector, visible: Boolean, enabled: Boolean, prominent: Boolean = false, onClick: () -> Unit) {
    val alpha = if (visible) 1f else 0f
    Column(
        Modifier
            .widthIn(min = 64.dp)
            .clickable(enabled = visible && enabled, onClick = onClick),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(
            Modifier.size(56.dp).background((if (prominent) Palette.text else Palette.raised).copy(alpha = alpha), CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, label, tint = (if (prominent) Palette.background else Palette.text).copy(alpha = alpha))
        }
        Text(label, color = Palette.secondary.copy(alpha = Palette.secondary.alpha * alpha), fontSize = 12.sp,
            fontWeight = FontWeight.Medium, modifier = Modifier.padding(top = 7.dp))
    }
}

/** Hlasitost posledních pár vteřin, nejnovější vpravo. */
@Composable
private fun LevelMeter(levels: List<Float>, live: Boolean, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        val step = 5.dp.toPx()
        val bar = 3.dp.toPx()
        val slots = (size.width / step).toInt().coerceAtLeast(1)
        val color = if (live) Palette.record else Palette.tertiary
        var x = size.width - bar
        for (level in levels.takeLast(slots).asReversed()) {
            val h = (level * size.height).coerceAtLeast(bar)
            drawRoundRect(color, Offset(x, (size.height - h) / 2), Size(bar, h), CornerRadius(bar / 2))
            x -= step
        }
        while (x >= 0) {
            drawRoundRect(Palette.hairline, Offset(x, (size.height - bar) / 2), Size(bar, bar), CornerRadius(bar / 2))
            x -= step
        }
    }
}
