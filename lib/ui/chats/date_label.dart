import '../../l10n/l10n.dart';

List<String> get _weekdays => [
  tr('Monday'),
  tr('Tuesday'),
  tr('Wednesday'),
  tr('Thursday'),
  tr('Friday'),
  tr('Saturday'),
  tr('Sunday'),
];

/// Time today, "Yesterday", a weekday within the week, otherwise the date.
String chatDateLabel(DateTime t, DateTime now) {
  String two(int v) => v.toString().padLeft(2, '0');
  // Calendar days, immune to daylight saving shifts.
  final days = DateTime.utc(now.year, now.month, now.day)
      .difference(DateTime.utc(t.year, t.month, t.day))
      .inDays;
  if (days == 0) return '${two(t.hour)}:${two(t.minute)}';
  if (days == 1) return tr('Yesterday');
  if (days > 1 && days < 7) return _weekdays[t.weekday - 1];
  return switch (currentLanguage) {
    AppLanguage.en => '${_months[t.month - 1]} ${t.day}, ${t.year}',
    AppLanguage.zh => '${t.year}/${t.month}/${t.day}',
    AppLanguage.ru => '${two(t.day)}.${two(t.month)}.${two(t.year % 100)}',
  };
}

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];
