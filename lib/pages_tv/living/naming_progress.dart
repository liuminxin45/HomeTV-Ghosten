import 'naming_index.dart';

/// Only counts cross the boundary to the wall. The denominator is available
/// main videos in this member's accounts, not episodes, editions or works.
enum AiConnection { waiting, disabled, offline, ready }

typedef NamingProgress =
    ({int identified, int applied, int pending, int queued, int review, int failed, AiConnection connection});

extension ProgressTotals on NamingProgress {
  int get total => identified + pending + queued + review + failed;
  int get waiting => pending + queued;
  int get processed => total - waiting;
}

/// Used both while restoring the encrypted index and after an idle batch.
/// Unknown or protected names are not waiting on a job that will never run.
final class ProgressCounter {
  int _identified = 0, _applied = 0, _pending = 0, _queued = 0, _review = 0, _failed = 0;

  void add(NameItem? item) {
    if (item == null) {
      _pending++;
      return;
    }
    if (!item.available || item.status == 'extra') return;
    switch (item.status) {
      case 'applied':
      case 'manual':
      case 'provided':
      case 'local':
        if (item.title?.isNotEmpty ?? false) {
          _identified++;
          if (item.status == 'applied') _applied++;
        } else {
          _review++;
        }
      case 'queued':
        _queued++;
      case 'failed':
        if (item.data['retryAt'] is int && (item.data['retries'] as int? ?? 0) < 2 && item.sendable) {
          _pending++;
        } else {
          _failed++;
        }
      case 'pending':
        if (item.sendable) {
          _pending++;
        } else {
          _review++;
        }
      default:
        _review++;
    }
  }

  NamingProgress snapshot(AiConnection connection) => (
    identified: _identified,
    applied: _applied,
    pending: _pending,
    queued: _queued,
    review: _review,
    failed: _failed,
    connection: connection,
  );
}
