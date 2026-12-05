import '../../../data/repositories/workbench_repository.dart';
import '../../core/kit.dart';

enum UsageTab {
  quota('Quotas'),
  daily('Daily'),
  projects('Projects');

  const UsageTab(this.label);
  final String label;
}

String _when(Object? value) {
  final time = value is String ? DateTime.tryParse(value)?.toLocal() : null;
  return time == null ? 'Unknown' : time.toString().split('.').first;
}

String _percent(Object? value) {
  if (value is! num || !value.isFinite || value < 0 || value > 100) return 'Unknown';
  return '${value.toStringAsFixed(value == value.roundToDouble() ? 0 : 1)}%';
}

String _tokens(Object? value) =>
    value is num ? value.toInt().toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',') : 'Unknown';

List<RowSpec> usageRows(WorkbenchData data, UsageTab tab) {
  final rows = <RowSpec>[
    NoteRow(
      id: 'sample',
      text: '${data['cached'] == true ? 'Cached sample' : 'Sampled'} · ${_when(data['fetched_at'])}',
    ),
  ];
  void info(String id, String text) => rows.add(NoteRow(id: id, text: text));
  void field(String id, String title, String detail) =>
      rows.add(EntityRow(id: id, title: title, subtitle: detail, subtitleMaxLines: 6));
  switch (tab) {
    case UsageTab.quota:
      rows.add(const HeaderRow(id: 'codex', label: 'Codex'));
      final codex = workbenchRows(data['codex_limits']);
      if (data['quota_stale'] == true) info('stale', 'Showing the last available Codex quota.');
      if (data['quota_error'] case final String s when s.isNotEmpty) info('quotaError', s);
      if (codex.isEmpty) field('weekly', 'Weekly remaining', _percent(data['weekly_remaining']));
      for (final (i, v) in codex.indexed) {
        field(
          'codex$i',
          '${v['label']}',
          '${_percent(v['remaining_percent'])} remaining · Resets ${_when(v['reset_at'])}',
        );
      }
      if (data['reset_credit_expiries'] case final List expiries when expiries.isNotEmpty) {
        info('credits', 'Reset credits expire · ${expiries.map(_when).join(', ')}');
      }
      final gemini = data['gemini'];
      rows.add(
        HeaderRow(
          id: 'gemini',
          label: gemini is Map && gemini['tier'] is String ? 'Gemini · ${gemini['tier']}' : 'Gemini',
        ),
      );
      if (gemini is! Map) {
        info('unavailable', 'Quota unavailable.');
        break;
      }
      if (gemini['stale'] == true) info('geminiStale', 'Cached Gemini sample · ${_when(gemini['fetched_at'])}');
      if (gemini['error'] case final String s when s.isNotEmpty) info('geminiError', s);
      final models = workbenchRows(gemini['limits']);
      if (models.isEmpty) info('models', 'No model quota available.');
      for (final (i, v) in models.indexed) {
        final amount = v['remaining_amount'];
        final balance = v['disabled'] == true
            ? 'Disabled'
            : v['remaining_percent'] != null
            ? '${_percent(v['remaining_percent'])} remaining'
            : amount != null
            ? '$amount remaining'
            : 'Unknown';
        field(
          'model$i',
          '${v['label']}',
          [
            if (v['window'] case final String w when w.isNotEmpty) w,
            balance,
            'Resets ${_when(v['reset_at'])}',
          ].join(' · '),
        );
      }
    case UsageTab.daily:
      field('today', 'Today', '${_tokens(data['daily_token_total'])} tokens');
      field(
        'total',
        'Last 30 days',
        'Codex ${_tokens(data['codex_token_total'])} · OpenCode ${_tokens(data['opencode_token_total'])}',
      );
      if (data['token_error'] case final String s when s.isNotEmpty) info('tokenError', s);
      final days = workbenchRows(data['days'])..sort((a, b) => '${b['day']}'.compareTo('${a['day']}'));
      for (final day in days) {
        field(
          'day${day['day']}',
          '${day['day']}',
          'Codex ${_tokens(day['codex'])} · OpenCode ${_tokens(day['opencode'])}\n'
              'Weekly quota used · ${_percent(day['codex_weekly_used_percent'])}',
        );
      }
    case UsageTab.projects:
      rows.add(const HeaderRow(id: 'openCode', label: 'OpenCode · last 30 days'));
      if (data['token_error'] case final String s when s.isNotEmpty) info('tokenError', s);
      final projects = workbenchRows(data['opencode_projects'])
        ..sort((a, b) => ((b['total'] as num?) ?? 0).compareTo((a['total'] as num?) ?? 0));
      if (projects.isEmpty) info('empty', 'No project usage recorded.');
      for (final (i, p) in projects.indexed) {
        field('project$i', '${p['name']}', '${_tokens(p['total'])} tokens · Today ${_tokens(p['daily'])}');
      }
  }
  return rows;
}
