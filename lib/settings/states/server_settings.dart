import 'package:bloc/bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

import '../../app/states/app.dart';
import '../../globals.dart';
import '../models/db/server.dart';

part 'server_settings.freezed.dart';

class ServerSettingsCubit extends Cubit<ServerSettingsState> {
  final AppCubit app;
  bool _loggingIn = false;

  ServerSettingsCubit(super.initialState, this.app) {
    canDelete();
  }

  useServer(bool value) async {
    await db.useServer(state.server);
    await fileDb.useServer(state.server);
    Server s = state.server.copyWith(inUse: true);
    emit(state.copyWith(server: s));
    app.setServer(state.server);
  }

  addHeader(String key, String value) {
    final Map<String, String> headers = Map.from(state.server.customHeaders);
    headers[key] = value;
    emit(state.copyWith.server(customHeaders: headers));
    db.upsertServer(state.server);
    fileDb.upsertServer(state.server);
  }

  removeHeader(String key) {
    final Map<String, String> headers = Map.from(state.server.customHeaders);
    headers.remove(key);
    emit(state.copyWith.server(customHeaders: headers));
    db.upsertServer(state.server);
    fileDb.upsertServer(state.server);
  }

  Future<void> logOut() async {
    Server s = state.server.copyWith(sidCookie: null, authToken: null);
    await db.upsertServer(s);
    if (s.inUse) {
      await fileDb.useServer(s);
    }
    emit(state.copyWith(server: s));
    // we only refresh the app if the app is currently on this server
    if (app.state.server?.url == s.url) {
      app.setServer(s.copyWith());
    }
  }

  Future<void> logInWithToken() async {
    if (_loggingIn) return;
    _loggingIn = true;
    final url = state.server.url;
    try {
      await service.logIn(url);
      final server = db.getServer(url);
      if (server == null) return;
      if (!isClosed) emit(state.copyWith(server: server));
      if (app.state.server?.url == url) {
        app.setServer(server);
      }
    } finally {
      _loggingIn = false;
    }
  }

  Future<void> logInWithCookie(String username, String password) async {
    var s = state.server.copyWith();
    String cookie = await service.loginWithCookies(
      s.url,
      username,
      password,
      headers: s.customHeaders,
    );
    s = s.copyWith(sidCookie: cookie);
    await db.upsertServer(s);
    if (s.inUse) {
      fileDb.useServer(s);
    }
    emit(state.copyWith(server: s));
    // we only refresh the app if the app is currently on this server
    if (app.state.server?.url == s.url) {
      app.setServer(s);
    }
  }

  deleteServer() async {
    await db.deleteServer(state.server);

    Server currentServer = await db.getCurrentlySelectedServer();
    emit(state.copyWith());
    app.setServer(currentServer);
  }

  Future<void> canDelete() async {
    bool canDelete = (await db.getServers()).length > 1;
    emit(state.copyWith(canDelete: canDelete));
  }
}

@freezed
sealed class ServerSettingsState with _$ServerSettingsState {
  const factory ServerSettingsState({
    required Server server,
    @Default(false) bool canDelete,
  }) = _ServerSettingsState;

  const ServerSettingsState._();

  bool get hasBasicAuth => server.customHeaders.containsKey("Authorization");
}
