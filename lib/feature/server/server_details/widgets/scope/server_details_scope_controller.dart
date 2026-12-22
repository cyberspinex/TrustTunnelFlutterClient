import 'package:flutter/foundation.dart';
import 'package:trusttunnel/common/error/model/presentation_exception.dart';
import 'package:trusttunnel/common/error/model/presentation_field.dart';
import 'package:trusttunnel/common/models/value_data.dart';
import 'package:trusttunnel/data/model/routing_profile.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/data/model/tls_authentication_type.dart';
import 'package:trusttunnel/data/model/tls_fingerprint.dart';
import 'package:trusttunnel/data/model/vpn_protocol.dart';
import 'package:trusttunnel/feature/server/server_details/controller/tv_server_save_result.dart';

typedef DataChangedCallback = void Function({
  String? serverName,
  String? ipAddress,
  String? domain,
  String? username,
  String? password,
  bool? enableIpv6,
  String? pathToPemFile,
  VpnProtocol? protocol,
  TlsFingerprint? tlsFingerprint,
  String? routingProfileId,
  List<String>? dnsServers,
  ValueData<String>? clientRandom,
  TlsAuthenticationType? tlsAuthenticationType,
  ValueData<String>? clientRandomAuthKey,
  ValueData<String>? customSni,
});

typedef TvSaveCallback = Future<TvServerSaveOutcome> Function({
  required bool asCopy,
  required String Function(String name, int number) numberedName,
  required Future<bool> Function() canReplace,
  required Future<void> Function(ServerData data) onReplaced,
});

abstract class ServerDetailsScopeController {
  abstract final ServerData data;
  abstract final List<RoutingProfile> routingProfiles;
  abstract final List<PresentationField> fieldErrors;

  abstract final String? id;

  abstract final bool loading;

  abstract final bool editing;

  abstract final bool hasChanges;

  abstract final PresentationException? error;

  abstract final void Function() fetchServer;

  abstract final DataChangedCallback changeData;

  abstract final void Function(ValueChanged<String> onSaved) submit;

  abstract final void Function(ValueChanged<String> onSaved) delete;

  abstract final void Function() pickPemCertificate;

  abstract final void Function() clearPemCertificate;

  abstract final void Function(ServerData Function(ServerData)) updateTvDraft;
  abstract final TvSaveCallback saveTv;
  abstract final Future<bool> Function({required bool pickFile}) changeCertificate;
}
