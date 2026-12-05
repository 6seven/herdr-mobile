import 'package:herdr_mobile/data/host/host_link.dart';

import 'fake_transport.dart';

class WorkbenchHost extends FakeTransport {
  WorkbenchHost()
    : super(
        snapshotJson(
          workspaces: [(id: 'w1', label: 'Canopy'), (id: 'w2', label: 'Canopy')],
          panes: [
            (id: 'p1', ws: 'w1', agent: 'codex', status: 'idle'),
            (id: 'p2', ws: 'w2', agent: null, status: 'idle'),
            (id: 'p3', ws: 'w2', agent: null, status: 'idle'),
          ],
        ),
      ) {
    for (final p in snapshot['panes']) {
      p['terminal_id'] = 'term_${p['pane_id']}';
    }
    onHostCall = answer;
  }
  bool supported = true;
  bool bound = false;
  bool created = false;
  final writes = <String>[];
  final binding = {
    'session': 'pmgr',
    'workspace_id': 'w1',
    'tab_id': 'w1:t1',
    'pane_id': 'p1',
    'terminal_id': 'term_p1',
  };
  @override
  Future<Map<String, dynamic>> request(String method, [Map<String, dynamic> params = const {}]) async {
    if (method == 'pane.read') {
      return {
        'read': {'text': 'Original conversation in ${params['pane_id']}', 'truncated': false},
      };
    }
    return super.request(method, params);
  }

  Future<Object?> answer(String service, String method, Map<String, Object?> args) async {
    if (service != 'pmgr' || !supported) throw const HostException('unknown_service', 'Service unavailable');
    final result = switch (method) {
      'capabilities' => {
        'protocol': 1,
        'herdr_session': 'pmgr',
        'bindings': [
          for (final t in ['project:game', 'workspace:checkout', 'issue:studio:42', if (created) 'issue:studio:43'])
            {'target_id': t, ...binding},
        ],
      },
      'issues' => {
        'count': 3,
        'items': [
          for (final (instance, id, subject) in [
            ('studio', '42', 'Restore preview'),
            ('partner', '42', 'Review audio'),
            ('studio', '43', 'Prepare lighting'),
          ])
            {'redmine_id': instance, 'issue_id': id, 'subject': subject, 'project': 'Canopy', 'status': 'In progress'},
        ],
      },
      'projects' => {
        'count': 2,
        'items': [
          {'id': 'game', 'name': 'Canopy'},
          {'id': 'new', 'name': 'New project'},
        ],
      },
      'workspaces' => {
        'count': 1,
        'items': [
          {'id': 'workspace:checkout', 'name': 'Canopy', 'branch_name': 'main'},
        ],
      },
      'issue' => {
        'issue_id': args['id'],
        'subject': args['id'] == '43' ? 'Prepare lighting' : 'Restore preview',
        'description': 'Check the current build.',
        'project_binding': {
          'main_project': args['id'] == '43' && !bound ? null : {'id': 'game', 'name': 'Canopy'},
        },
      },
      'bind' => _bind(args),
      'open' => _open(args),
      'usage' => {
        'fetched_at': '2026-12-05T08:00:00Z',
        'cached': args['cached_only'] == true,
        'codex_limits': [
          {'label': '5h', 'remaining_percent': 0, 'reset_at': '2026-12-05T12:00:00Z'},
          {'label': '7d', 'remaining_percent': null},
        ],
        'gemini': {
          'tier': 'Pro',
          'limits': [
            {'label': 'Gemini Pro', 'remaining_percent': 81.5},
          ],
        },
        'daily_token_total': 2050,
        'codex_token_total': 5000,
        'opencode_token_total': 350,
        'days': [
          {'day': '2026-12-05', 'codex': 2000, 'opencode': 50, 'codex_weekly_used_percent': null},
        ],
        'opencode_projects': [
          {'name': 'Canopy', 'total': 350, 'daily': 50},
        ],
      },
      _ => throw StateError(method),
    };
    return {'ok': true, 'result': result};
  }

  Map<String, dynamic> _bind(Map<String, Object?> args) {
    writes.add('bind:${args['redmine_id']}:${args['id']}:${args['project_id']}');
    bound = true;
    return {
      'main_project': {'id': 'game'},
    };
  }

  Map<String, dynamic> _open(Map<String, Object?> args) {
    writes.add('open:${args['kind']}:${args['id']}');
    created = true;
    return binding;
  }
}
