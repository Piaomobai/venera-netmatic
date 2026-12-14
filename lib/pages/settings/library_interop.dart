part of 'settings_page.dart';

/// Remote libraries: OPDS catalogs, Komga and Kavita servers added as
/// built-in comic sources.
class RemoteLibrarySettingsView extends StatefulWidget {
  const RemoteLibrarySettingsView({super.key});

  @override
  State<RemoteLibrarySettingsView> createState() =>
      _RemoteLibrarySettingsViewState();
}

class _RemoteLibrarySettingsViewState extends State<RemoteLibrarySettingsView> {
  final manager = RemoteLibraryManager.instance;
  final _busy = <String>{};

  @override
  void initState() {
    super.initState();
    manager.addListener(_changed);
  }

  @override
  void dispose() {
    manager.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _edit([RemoteLibraryConnection? existing]) async {
    await context.to(() => RemoteLibraryEditor(existing: existing));
    if (mounted) setState(() {});
  }

  Future<void> _refresh(RemoteLibraryConnection connection) async {
    setState(() => _busy.add(connection.id));
    try {
      await manager.save(connection);
      App.forceRebuild();
      if (mounted) context.showMessage(message: 'Refreshed'.tl);
    } catch (e) {
      if (mounted) context.showMessage(message: e.toString().tl);
    } finally {
      if (mounted) setState(() => _busy.remove(connection.id));
    }
  }

  void _delete(RemoteLibraryConnection connection) {
    showConfirmDialog(
      context: App.rootContext,
      title: 'Delete'.tl,
      content: 'Delete remote library "@n"? Downloaded comics are kept.'
          .tlParams({'n': connection.name}),
      btnColor: context.colorScheme.error,
      onConfirm: () async {
        await manager.delete(connection.id);
        App.forceRebuild();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final connections = manager.connections;
    return PopUpWidgetScaffold(
      title: 'Remote Libraries'.tl,
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Add an OPDS catalog, Komga or Kavita server. Each library works '
                    'like a comic source: browse it in Explore and Categories, '
                    'search it (also in aggregated search), read, favorite and '
                    'download comics to the local library.'
                .tl,
          ),
          const SizedBox(height: 16),
          if (connections.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Text(
                'No remote libraries yet'.tl,
                textAlign: TextAlign.center,
              ),
            ),
          for (final connection in connections)
            Card(
              child: ListTile(
                leading: Icon(switch (connection.type) {
                  RemoteLibraryType.opds => Icons.rss_feed,
                  RemoteLibraryType.komga => Icons.auto_stories,
                  RemoteLibraryType.kavita => Icons.menu_book,
                }),
                title: Text(connection.name),
                subtitle: Text(
                  '${connection.type.displayName} · ${connection.url}'
                  '${connection.categories.isEmpty ? '' : ' · ${'@n libraries'.tlParams({'n': connection.categories.length})}'}',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_busy.contains(connection.id))
                      const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      IconButton(
                        tooltip: 'Refresh'.tl,
                        onPressed: () => _refresh(connection),
                        icon: const Icon(Icons.refresh),
                      ),
                    IconButton(
                      tooltip: 'Edit'.tl,
                      onPressed: () => _edit(connection),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                    IconButton(
                      tooltip: 'Delete'.tl,
                      onPressed: () => _delete(connection),
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: () => _edit(),
              icon: const Icon(Icons.add),
              label: Text('Add remote library'.tl),
            ),
          ),
        ],
      ),
    );
  }
}

class RemoteLibraryEditor extends StatefulWidget {
  const RemoteLibraryEditor({super.key, this.existing});

  final RemoteLibraryConnection? existing;

  @override
  State<RemoteLibraryEditor> createState() => _RemoteLibraryEditorState();
}

class _RemoteLibraryEditorState extends State<RemoteLibraryEditor> {
  final _formKey = GlobalKey<FormState>();
  late RemoteLibraryType _type;
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _url = TextEditingController(text: widget.existing?.url);
  late final _user = TextEditingController(text: widget.existing?.username);
  late final _password = TextEditingController(text: widget.existing?.password);
  late final _apiKey = TextEditingController(text: widget.existing?.apiKey);
  bool _testing = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _type = widget.existing?.type ?? RemoteLibraryType.komga;
  }

  @override
  void dispose() {
    for (final c in [_name, _url, _user, _password, _apiKey]) {
      c.dispose();
    }
    super.dispose();
  }

  RemoteLibraryConnection _value() {
    final existing = widget.existing;
    final useApiKey = _type != RemoteLibraryType.opds;
    final useLogin = _type != RemoteLibraryType.kavita;
    if (existing == null) {
      return RemoteLibraryConnection.create(
        name: _name.text,
        type: _type,
        url: _url.text,
        username: useLogin ? _user.text : '',
        password: useLogin ? _password.text : '',
        apiKey: useApiKey ? _apiKey.text : '',
      );
    }
    return existing.copyWith(
      name: _name.text.trim(),
      type: _type,
      url: _url.text,
      username: useLogin ? _user.text.trim() : '',
      password: useLogin ? _password.text : '',
      apiKey: useApiKey ? _apiKey.text.trim() : '',
    );
  }

  Future<void> _run(bool save) async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final value = _value();
    final error = value.validationError();
    if (error != null) {
      setState(() => _message = error.tl);
      return;
    }
    setState(() {
      _testing = true;
      _message = 'Connecting...'.tl;
    });
    try {
      if (save) {
        await RemoteLibraryManager.instance.save(value);
        App.forceRebuild();
        if (mounted) context.pop();
        return;
      }
      final categories = await RemoteLibraryManager.instance.test(value);
      if (mounted) {
        setState(
          () => _message =
              '${'Connection successful'.tl}\n${categories.map((c) => c.title).join(' · ')}',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => _message = '${'Connection failed'.tl}: ${e.toString().tl}',
        );
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    bool obscure = false,
    String? hint,
    String? helper,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextFormField(
        controller: controller,
        obscureText: obscure,
        decoration: InputDecoration(
          border: const OutlineInputBorder(),
          labelText: label.tl,
          hintText: hint,
          helperText: helper,
          helperMaxLines: 3,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hint = switch (_type) {
      RemoteLibraryType.opds => 'http://192.168.1.10:25600/opds/v1.2/catalog',
      RemoteLibraryType.komga => 'http://192.168.1.10:25600',
      RemoteLibraryType.kavita => 'http://192.168.1.10:5000',
    };
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.existing == null
              ? 'Add remote library'.tl
              : 'Edit remote library'.tl,
        ),
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            DropdownButtonFormField<RemoteLibraryType>(
              initialValue: _type,
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                labelText: 'Server type'.tl,
              ),
              items: RemoteLibraryType.values
                  .map(
                    (value) => DropdownMenuItem(
                      value: value,
                      child: Text(value.displayName),
                    ),
                  )
                  .toList(),
              onChanged: (value) => setState(() => _type = value ?? _type),
            ),
            const SizedBox(height: 10),
            _field(_name, 'Name'),
            _field(
              _url,
              _type == RemoteLibraryType.opds ? 'Catalog URL' : 'Server URL',
              hint: hint,
            ),
            if (_type != RemoteLibraryType.opds)
              _field(
                _apiKey,
                'API key',
                obscure: true,
                helper: _type == RemoteLibraryType.kavita
                    ? 'Kavita: User settings → Auth keys (or API key on older versions).'
                          .tl
                    : 'Komga: Account settings → API keys. Or leave empty and use username and password.'
                          .tl,
              ),
            if (_type != RemoteLibraryType.kavita) ...[
              _field(_user, 'Username'),
              _field(_password, 'Password', obscure: true),
            ],
            if (Uri.tryParse(_url.text)?.scheme == 'http')
              ListTile(
                leading: const Icon(Icons.warning_amber_outlined),
                title: Text(
                  'HTTP sends credentials without encryption. Use it only in a trusted LAN.'
                      .tl,
                ),
              ),
            if (_message != null) SelectableText(_message!),
            const SizedBox(height: 16),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _testing ? null : () => _run(false),
                  icon: const Icon(Icons.cable),
                  label: Text('Test connection'.tl),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: _testing ? null : () => _run(true),
                  child: Text('Save'.tl),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// OPDS catalog server for other reading apps in the LAN.
class OpdsServerSettingsView extends StatefulWidget {
  const OpdsServerSettingsView({super.key});

  @override
  State<OpdsServerSettingsView> createState() => _OpdsServerSettingsViewState();
}

class _OpdsServerSettingsViewState extends State<OpdsServerSettingsView> {
  final server = OpdsServer.instance;
  late final Map<String, dynamic> _config = Map<String, dynamic>.from(
    appdata.settings['opdsServer'] as Map? ?? const {},
  );
  late final _port = TextEditingController(text: '${_config['port'] ?? 8081}');
  late final _user = TextEditingController(
    text: '${_config['username'] ?? 'venera'}',
  );
  late final _password = TextEditingController(
    text: '${_config['password'] ?? ''}',
  );
  List<String> _urls = const [];
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    server.addListener(_changed);
    _loadUrls();
  }

  @override
  void dispose() {
    server.removeListener(_changed);
    _port.dispose();
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
    _loadUrls();
  }

  Future<void> _loadUrls() async {
    final port = server.port;
    final urls = port == null ? <String>[] : await OpdsServer.lanUrls(port);
    if (mounted) setState(() => _urls = urls);
  }

  Future<void> _apply({required bool enabled}) async {
    var port = int.tryParse(_port.text.trim());
    if (port == null || port < 1024 || port > 65535) {
      if (enabled) {
        context.showMessage(message: 'Use a port between 1024 and 65535'.tl);
        return;
      }
      // Turning the server off must work whatever the port field holds.
      port = _config['port'] is int ? _config['port'] as int : null;
    }
    if (enabled && _password.text.isEmpty) {
      context.showMessage(message: 'Set a password first'.tl);
      return;
    }
    setState(() => _applying = true);
    _config
      ..['enabled'] = enabled
      ..['port'] = port ?? _config['port']
      ..['username'] = _user.text.trim().isEmpty ? 'venera' : _user.text.trim()
      ..['password'] = _password.text;
    appdata.settings['opdsServer'] = Map<String, dynamic>.from(_config);
    await appdata.saveData(false);
    await server.applySettings();
    if (mounted) setState(() => _applying = false);
  }

  @override
  Widget build(BuildContext context) {
    final running = server.isRunning;
    return PopUpWidgetScaffold(
      title: 'OPDS Server'.tl,
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Publish the local library and NAS libraries as an OPDS catalog. '
                    'KOReader, Panels, Chunky and other OPDS readers on the same '
                    'network can browse, stream pages or download chapters as CBZ. '
                    'Downloaded comics are served as they are, without conversion.'
                .tl,
          ),
          const SizedBox(height: 8),
          if (App.isMobile)
            Text(
              'The server only runs while Venera is open in the foreground.'.tl,
              style: TextStyle(color: context.colorScheme.outline),
            ),
          const SizedBox(height: 16),
          SwitchListTile(
            title: Text('Enable OPDS server'.tl),
            subtitle: Text(
              running
                  ? 'Running'.tl
                  : server.lastError != null
                  ? '${'Not running'.tl}: ${server.lastError}'
                  : 'Not running'.tl,
            ),
            value: _config['enabled'] == true,
            onChanged: _applying ? null : (value) => _apply(enabled: value),
          ),
          SwitchListTile(
            title: Text('Include NAS libraries'.tl),
            value: _config['includeNas'] != false,
            onChanged: _applying
                ? null
                : (value) {
                    _config['includeNas'] = value;
                    _apply(enabled: _config['enabled'] == true);
                  },
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _port,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: 'Port'.tl,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _user,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: 'Username'.tl,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _password,
            obscureText: true,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: 'Password'.tl,
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _applying
                  ? null
                  : () => _apply(enabled: _config['enabled'] == true),
              child: Text('Apply'.tl),
            ),
          ),
          if (running) ...[
            const SizedBox(height: 16),
            Text('Catalog address'.tl, style: ts.s16),
            for (final url in _urls)
              ListTile(
                title: SelectableText(url),
                trailing: IconButton(
                  icon: const Icon(Icons.copy),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: url));
                    context.showMessage(message: 'Copied'.tl);
                  },
                ),
              ),
          ],
        ],
      ),
    );
  }
}
