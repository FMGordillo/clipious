import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:clipious/settings/models/errors/cannot_add_server_error.dart';
import 'package:clipious/settings/models/errors/server_already_exists.dart';
import 'package:clipious/settings/models/errors/wrong_thumbnail_url.dart';

import '../../globals.dart';
import '../models/db/server.dart';

part 'add_server.freezed.dart';

class AddServerCubit extends Cubit<AddServerState> {
  static const _requestTimeout = Duration(seconds: 15);

  final TextEditingController urlController = TextEditingController(
    text: kIsWeb ? Uri.base.origin : 'https://',
  );
  final TextEditingController headerNameController = TextEditingController();
  final TextEditingController headerValueController = TextEditingController();

  AddServerCubit(super.initialState) {
    if (kIsWeb) emit(state.copyWith(valid: validUrl));
    urlController.addListener(() {
      emit(state.copyWith(valid: validUrl));
    });
  }

  @override
  Future<void> close() {
    urlController.dispose();
    headerNameController.dispose();
    headerValueController.dispose();
    return super.close();
  }

  Future<Server?> validateServer() async {
    emit(state.copyWith(loading: true));
    try {
      var serverUrl = urlController.value.text.trim();

      if (serverUrl.endsWith("/")) {
        serverUrl = serverUrl.substring(0, serverUrl.length - 1);
      }

      if (db.getServer(serverUrl) != null) {
        throw ServerAlreadyExists();
      }

      await service
          .validateServer(serverUrl, state.headers)
          .timeout(_requestTimeout);

      if (state.advancedTest) {
        Server server = Server(url: serverUrl, customHeaders: state.headers);
        final video = await service
            .getVideo('dQw4w9WgXcQ', serverOverride: server)
            .timeout(_requestTimeout);

        final invalidThumbnailUrls = video.videoThumbnails
            .map((e) => e.url)
            .any((u) => u.startsWith("/"));

        if (invalidThumbnailUrls) {
          throw WrongThumbnailUrl();
        }
      }

      return Server(url: serverUrl, customHeaders: state.headers);
    } on TimeoutException catch (error) {
      throw CannotAddServerError(error: error.toString());
    } finally {
      if (!isClosed) emit(state.copyWith(loading: false));
    }
  }

  setShowAdvanced(bool advanced) {
    emit(state.copyWith(showAdvanced: advanced));
  }

  addHeader(String key, String value) {
    final Map<String, String> headers = Map.from(state.headers);
    headers[key] = value;
    emit(state.copyWith(headers: headers));
  }

  removeHeader(String key) {
    final Map<String, String> headers = Map.from(state.headers);
    headers.remove(key);
    emit(state.copyWith(headers: headers));
  }

  bool get validUrl {
    var regExp = RegExp(r'^(http://|https://)');
    if (!urlController.text.trim().startsWith(regExp)) {
      return false;
    }

    final urlWithoutProtocol = urlController.text.replaceAll(regExp, "").trim();

    if (urlWithoutProtocol.isEmpty) {
      return false;
    }

    return true;
  }

  setAdvancedTest(bool advancedTest) {
    emit(state.copyWith(advancedTest: advancedTest));
  }
}

@freezed
sealed class AddServerState with _$AddServerState {
  const factory AddServerState({
    @Default(false) bool loading,
    @Default(false) bool valid,
    @Default(false) bool showAdvanced,
    @Default(true) bool advancedTest,
    @Default({}) Map<String, String> headers,
  }) = _AddServerState;
}
