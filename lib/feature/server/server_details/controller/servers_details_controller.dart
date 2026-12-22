import 'package:flutter/foundation.dart';
import 'package:trusttunnel/common/controller/concurrency/sequential_controller_handler.dart';
import 'package:trusttunnel/common/controller/controller/state_controller.dart';
import 'package:trusttunnel/common/error/exception_utils.dart';
import 'package:trusttunnel/common/error/model/enum/presentation_field_exception_code.dart';
import 'package:trusttunnel/common/error/model/presentation_code_exception.dart';
import 'package:trusttunnel/common/error/model/presentation_exception.dart';
import 'package:trusttunnel/common/error/model/presentation_field.dart';
import 'package:trusttunnel/common/models/value_data.dart';
import 'package:trusttunnel/common/utils/server_name_utils.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/data/model/tls_authentication_type.dart';
import 'package:trusttunnel/data/model/tls_fingerprint.dart';
import 'package:trusttunnel/data/model/vpn_protocol.dart';
import 'package:trusttunnel/data/repository/routing_repository.dart';
import 'package:trusttunnel/data/repository/server_repository.dart';
import 'package:trusttunnel/feature/server/server_details/controller/servers_details_states.dart';
import 'package:trusttunnel/feature/server/server_details/controller/tv_server_save_result.dart';
import 'package:trusttunnel/feature/server/server_details/domain/service/server_details_service.dart';

/// {@template products_controller}
/// Controller for managing products and purchase operations.
/// {@endtemplate}
final class ServerDetailsController extends BaseStateController<ServerDetailsState> with SequentialControllerHandler {
  final ServerRepository _repository;
  final RoutingRepository _routingRepository;
  final ServerDetailsService _detailsService;
  final String? _serverId;
  final bool exactDraft;

  /// {@macro products_controller}
  ServerDetailsController({
    required this._repository,
    required this._routingRepository,
    required this._detailsService,
    required this._serverId,
    this.exactDraft = false,
    super.initialState = const ServerDetailsState.initial(),
  });

  /// Make a purchase for the given product ID
  void fetch({required String Function(String name, int number) numberedName}) {
    handle(
      () async {
        setState(
          ServerDetailsState.loading(
            data: state.data,
            initialData: state.initialData,
            fieldErrors: _getFieldErrorsWithTlsLengthCheck(state.data),
            routingProfiles: state.routingProfiles,
          ),
        );

        final profiles = await _routingRepository.getAllProfiles();
        if (_serverId == null) {
          String serverName = state.data.name.trim();

          if (serverName.isNotEmpty) {
            final servers = await _repository.getAllServers();
            serverName = ServerNameUtils.findAvailable(
              baseName: serverName,
              otherNames: servers.map((server) => server.serverData.name),
              numberedName: numberedName,
            );
          }

          setState(
            ServerDetailsState.idle(
              data: state.data.copyWith(
                name: serverName,
                dnsServers: exactDraft ? null : state.data.normalizedDnsServers,
              ),
              initialData: state.initialData,
              fieldErrors: state.fieldErrors,
              routingProfiles: profiles,
            ),
          );

          return;
        }

        final server = await _repository.getServerById(id: _serverId);

        if (server == null) {
          throw const PresentationNotFoundException();
        }

        final data = exactDraft
            ? server.serverData
            : server.serverData.copyWith(dnsServers: server.serverData.normalizedDnsServers);

        setState(
          ServerDetailsState.idle(
            data: data,
            initialData: data,
            fieldErrors: _getFieldErrorsWithTlsLengthCheck(data),
            routingProfiles: profiles,
          ),
        );
      },
      errorHandler: _onError,
      completionHandler: _onCompleted,
    );
  }

  void pickPemCertificate() => changeCertificate(pickFile: true);

  void clearPemCertificate() => changeCertificate(pickFile: false);

  Future<bool> changeCertificate({required bool pickFile}) async {
    var succeeded = false;
    await handle(
      () async {
        setState(
          ServerDetailsState.loading(
            data: state.data,
            initialData: state.initialData,
            fieldErrors: state.fieldErrors,
            routingProfiles: state.routingProfiles,
          ),
        );
        final certificate = pickFile ? await _repository.pickCertificate() : null;
        if (isDisposed) return;
        if (!pickFile || certificate != null) {
          setState(
            ServerDetailsState.idle(
              data: state.data.copyWith(certificate: ValueData(certificate)),
              initialData: state.initialData,
              fieldErrors: state.fieldErrors,
              routingProfiles: state.routingProfiles,
            ),
          );
        }
        succeeded = true;
      },
      errorHandler: _onError,
      completionHandler: _onCompleted,
    );
    return succeeded;
  }

  void dataChanged({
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
  }) => handle(
    () {
      final data = state.data.copyWith(
        name: serverName ?? state.data.name,
        ipAddress: (ipAddress ?? state.data.ipAddress).trim(),
        domain: (domain ?? state.data.domain).trim(),
        username: (username ?? state.data.username).trim(),
        password: (password ?? state.data.password).trim(),
        vpnProtocol: protocol ?? state.data.vpnProtocol,
        tlsFingerprint: tlsFingerprint ?? state.data.tlsFingerprint,
        routingProfileId: routingProfileId ?? state.data.routingProfileId,
        dnsServers: dnsServers,
        ipv6: enableIpv6 ?? state.data.ipv6,
        tlsPrefix: clientRandom,
        tlsAuthenticationType: tlsAuthenticationType,
        clientRandomAuthKey: clientRandomAuthKey,
        customSni: customSni == null ? null : ValueData(customSni.value?.trim()),
      );
      final tlsChanged = clientRandom != null || clientRandomAuthKey != null || tlsAuthenticationType != null;

      setState(
        ServerDetailsState.idle(
          fieldErrors: tlsChanged ? _getFieldErrorsWithTlsLengthCheck(data) : state.fieldErrors,
          initialData: state.initialData,
          routingProfiles: state.routingProfiles,
          data: data,
        ),
      );
    },
    errorHandler: _onError,
    completionHandler: _onCompleted,
  );

  void submit(void Function(String name) onSaved) => handle(
    () async {
      setState(
        ServerDetailsState.loading(
          data: state.data.copyWith(
            name: state.data.name.trim(),
            ipAddress: state.data.ipAddress.trim(),
            domain: state.data.domain.trim(),
            username: state.data.username.trim(),
            password: state.data.password.trim(),
            dnsServers: state.data.normalizedDnsServers,
            ipv6: state.data.ipv6,
            customSni: ValueData(state.data.customSni?.trim()),
          ),
          initialData: state.initialData,
          fieldErrors: state.fieldErrors,
          routingProfiles: state.routingProfiles,
        ),
      );

      final servers = await _repository.getAllServers();

      final List<PresentationField> filedErrors = _detailsService.validateData(
        data: state.data,
        otherServersNames: servers.map((server) => server.serverData.name).toSet()
          ..remove(
            state.initialData.name,
          ),
      );

      if (filedErrors.isEmpty) {
        final request = state.data.copyWith(
          tlsPrefix: ValueData(state.data.tlsPrefix?.trim()),
          clientRandomAuthKey: ValueData(state.data.clientRandomAuthKey?.trim()),
        );

        if (_serverId != null) {
          await _repository.setNewServer(
            id: _serverId,
            request: request,
          );
        } else {
          await _repository.addNewServer(
            request: request,
          );
        }
        onSaved(
          state.data.name,
        );
      }

      setState(
        ServerDetailsState.idle(
          data: state.data,
          initialData: state.initialData,
          fieldErrors: filedErrors,
          routingProfiles: state.routingProfiles,
        ),
      );
    },
    errorHandler: _onError,
    completionHandler: _onCompleted,
  );

  void updateTvDraft(ServerData Function(ServerData) update) => handle(() {
    final data = update(state.data);
    setState(
      ServerDetailsState.idle(
        data: data,
        initialData: state.initialData,
        fieldErrors: state.fieldErrors,
        routingProfiles: state.routingProfiles,
      ),
    );
  }, errorHandler: _onError);

  Future<TvServerSaveOutcome> saveTv({
    required bool asCopy,
    required String Function(String name, int number) numberedName,
    required Future<bool> Function() canReplace,
    required Future<void> Function(ServerData data) onReplaced,
  }) async {
    var result = TvServerSaveResult.failed;
    var fieldErrors = const <PresentationField>[];
    await handle(
      () async {
        final draft = state.data;
        final initial = state.initialData;
        final profiles = state.routingProfiles;
        setState(
          ServerDetailsState.loading(
            data: draft,
            initialData: initial,
            fieldErrors: const [],
            routingProfiles: profiles,
          ),
        );

        final existing = await _repository.getAllServers();
        final id = asCopy ? null : _serverId;
        final names = existing.where((server) => server.id != id).map((server) => server.serverData.name).toSet();
        final name = draft.name == initial.name && id != null ? initial.name : draft.name.trim();
        final request = draft.copyWith(
          name: asCopy && name.isNotEmpty
              ? ServerNameUtils.findAvailable(
                  baseName: name,
                  otherNames: names,
                  preferredName: numberedName(name, 0),
                  numberedName: numberedName,
                )
              : name,
          dnsServers: listEquals(draft.dnsServers, initial.dnsServers) ? null : draft.normalizedDnsServers,
          selected: id == null ? false : null,
        );
        if (id != null && draft.name == initial.name) names.remove(initial.name);
        final errors = _detailsService.validateData(data: request, otherServersNames: names);
        if (errors.isNotEmpty) {
          fieldErrors = errors;
          setState(
            ServerDetailsState.idle(
              data: draft,
              initialData: initial,
              fieldErrors: errors,
              routingProfiles: profiles,
            ),
          );
          result = TvServerSaveResult.invalid;
          return;
        }
        if (!(await _routingRepository.getAllProfiles()).any((profile) => profile.id == request.routingProfileId)) {
          result = TvServerSaveResult.missingRoutingProfile;
          return;
        }
        if (isDisposed) return;
        if (id != null) {
          if (!await canReplace() || isDisposed) {
            result = TvServerSaveResult.sessionChanged;
            return;
          }
          if (!await _repository.replaceServerIfUnchanged(id: id, expected: initial, request: request)) {
            result = TvServerSaveResult.profileChanged;
            return;
          }
        } else {
          await _repository.addNewServer(request: request);
        }
        await onReplaced(request);
        result = TvServerSaveResult.saved;
      },
      errorHandler: _onError,
      completionHandler: _onCompleted,
    );
    return (result: result, fieldErrors: fieldErrors);
  }

  void delete(
    void Function(String name) onDeleted,
  ) => handle(
    () async {
      setState(
        ServerDetailsState.loading(
          data: state.data,
          initialData: state.initialData,
          fieldErrors: state.fieldErrors,
          routingProfiles: state.routingProfiles,
        ),
      );

      await _repository.removeServer(serverId: _serverId!);

      setState(
        ServerDetailsState.idle(
          data: state.data,
          initialData: state.initialData,
          fieldErrors: state.fieldErrors,
          routingProfiles: state.routingProfiles,
        ),
      );

      onDeleted(
        state.data.name,
      );
    },
    errorHandler: _onError,
    completionHandler: _onCompleted,
  );

  List<PresentationField> _getFieldErrorsWithTlsLengthCheck(ServerData data) {
    final lengthError = _detailsService.validateTlsInputLength(data);

    return [
      ?lengthError,
      ...state.fieldErrors.where((error) => error.code != PresentationFieldExceptionCode.maxLengthExceeded),
    ];
  }

  PresentationException _parseException(Object? exception) =>
      ExceptionUtils.toPresentationException(exception: exception);

  Future<void> _onError(Object? error, StackTrace _) async {
    final presentationException = _parseException(error);

    setState(
      ServerDetailsState.exception(
        exception: presentationException,
        data: state.data,
        initialData: state.initialData,
        fieldErrors: state.fieldErrors,
        routingProfiles: state.routingProfiles,
      ),
    );
  }

  Future<void> _onCompleted() async {
    if (exactDraft && state.error != null) return;
    setState(
      ServerDetailsState.idle(
        data: state.data,
        initialData: state.initialData,
        fieldErrors: state.fieldErrors,
        routingProfiles: state.routingProfiles,
      ),
    );
  }
}
