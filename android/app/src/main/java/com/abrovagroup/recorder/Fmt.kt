package com.abrovagroup.recorder

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** Časy a délky česky, stejně jako v iPhonu. */
object Fmt {
    private val czech = Locale.forLanguageTag("cs-CZ")
    private val timeFormat = DateTimeFormatter.ofPattern("H:mm", czech)
    private val dayFormat = DateTimeFormatter.ofPattern("EEEE d. MMMM", czech)
    private val dayYearFormat = DateTimeFormatter.ofPattern("EEEE d. MMMM yyyy", czech)

    private fun local(millis: Long) = Instant.ofEpochMilli(millis).atZone(ZoneId.systemDefault())

    /** 0:07, 12:34, 1:02:03 */
    fun duration(seconds: Double): String {
        val total = seconds.toLong().coerceAtLeast(0)
        val h = total / 3600
        val m = (total % 3600) / 60
        val s = total % 60
        return if (h > 0) "%d:%02d:%02d".format(h, m, s) else "%d:%02d".format(m, s)
    }

    fun time(millis: Long): String = local(millis).format(timeFormat)

    /** Dnes, Včera, Středa 3. prosince (a rok, když není letošní). */
    fun day(millis: Long): String {
        val date = local(millis).toLocalDate()
        val today = LocalDate.now()
        return when (date) {
            today -> "Dnes"
            today.minusDays(1) -> "Včera"
            else -> date.format(if (date.year == today.year) dayFormat else dayYearFormat).capitalized()
        }
    }

    /** Středa 10. prosince 2026, 21:30 */
    fun full(millis: Long): String = local(millis).toLocalDate().format(dayYearFormat).capitalized() + ", " + time(millis)

    /** 1 nahrávka čeká, 3 nahrávky čekají, 5 nahrávek čeká */
    fun waiting(n: Int): String = when (n) {
        1 -> "1 nahrávka čeká na Mac"
        in 2..4 -> "$n nahrávky čekají na Mac"
        else -> "$n nahrávek čeká na Mac"
    }

    /** 1×, 1,25×, 1,5×, 2× */
    fun rate(rate: Float): String {
        val text = if (rate == rate.toInt().toFloat()) rate.toInt().toString() else rate.toString().trimEnd('0').replace('.', ',')
        return "$text×"
    }

    private fun String.capitalized() = replaceFirstChar { it.titlecase(czech) }
}
