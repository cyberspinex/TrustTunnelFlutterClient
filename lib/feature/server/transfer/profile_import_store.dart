import 'package:trusttunnel/common/utils/server_name_utils.dart';
import 'package:trusttunnel/common/utils/validation_utils.dart';
import 'package:trusttunnel/data/database/app_database.dart' show AppDatabase;
import 'package:trusttunnel/data/model/routing_profile.dart';
import 'package:trusttunnel/data/repository/routing_repository.dart';
import 'package:trusttunnel/data/repository/server_repository.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';

sealed class ImportDecision {
  const ImportDecision();
}

final class ImportedServer extends ImportDecision {
  final String id;
  const ImportedServer(this.id);
}

final class ConfirmCopy extends ImportDecision {
  final String name;
  const ConfirmCopy(this.name);
}

final class RoutesChanged extends ImportDecision {
  const RoutesChanged();
}

/// Uses the same Drift connection as both repositories. No VPN or default
/// selection operations belong in the insertion transaction.
class ProfileImportStore {
  final AppDatabase database;
  final RoutingRepository routing;
  final ServerRepository servers;

  const ProfileImportStore({required this.database, required this.routing, required this.servers});

  Future<List<RoutingProfile>> profiles() => routing.getAllProfiles();

  Future<ImportDecision> add(TransferPreview preview, RoutingProfile route, {String? confirmedCopy}) =>
      database.transaction(() async {
        if (!(await profiles()).contains(route)) return const RoutesChanged();

        final data = preview.server;
        final table = database.servers;
        final rows = await (database.selectOnly(table)..addColumns([table.name, table.ipAddress, table.domain])).get();
        final names = rows.map((row) => row.read(table.name)!).toList();
        final address = _address(data.ipAddress);
        final duplicate = rows.any(
          (row) =>
              _key(row.read(table.name)!) == _key(data.name) ||
              (_key(row.read(table.domain)!) == _key(data.domain) && _address(row.read(table.ipAddress)!) == address),
        );
        var name = data.name;
        if (duplicate || confirmedCopy != null) {
          name = ServerNameUtils.findAvailable(
            baseName: data.name,
            otherNames: names,
            preferredName: '${data.name.trim()} (2)',
            numberedName: (base, index) => '$base (${index + 1})',
          );
          // Never hold the transaction while the user is deciding. Recheck
          // the proposed name on return, including concurrent insertions.
          if (confirmedCopy != name) return ConfirmCopy(name);
        }
        final saved = await servers.addNewServer(
          request: data.copyWith(
            name: name,
            selected: false,
            routingProfileId: route.id,
            // DNS rows are unique per server. Keep first-occurrence order.
            dnsServers: data.normalizedDnsServers,
          ),
        );
        return ImportedServer(saved.id);
      });

  String _key(String value) => value.trim().toLowerCase();

  String _address(String value) {
    try {
      return _key(ValidationUtils.normalizeServerAddress(value));
    } on FormatException {
      return _key(value); // Legacy invalid rows must not block unrelated imports.
    }
  }
}
