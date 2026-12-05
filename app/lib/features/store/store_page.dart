import 'package:material_ui/material_ui.dart';

import '../../ui/layout.dart';

import '../../ui/widgets.dart';
import 'docker_apps_tab.dart';
import 'nix_tab.dart';
import 'packages_tab.dart';

class StorePage extends StatefulWidget {
  const StorePage({super.key});

  @override
  State<StorePage> createState() => _StorePageState();
}

class _StorePageState extends State<StorePage> {
  static const _labels = ['Compose 应用', '系统工具', 'Nix'];
  static const _pages = [DockerAppsTab(), PackagesTab(), NixTab()];
  int _selected = 0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth >= kSectionRailBreakpoint) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SubNav(
              items: _labels,
              index: _selected,
              onChanged: (index) => setState(() => _selected = index),
            ),
            Expanded(
              child: Column(
                children: [
                  if (_selected != 1) PageHeader(title: _labels[_selected]),
                  Expanded(child: _desktopPage()),
                ],
              ),
            ),
          ],
        );
      }
      return _mobile();
    },
  );

  Widget _desktopPage() => _selected == 1
      ? const PackagesTab(desktopHeader: true)
      : _pages[_selected];

  Widget _mobile() {
    return DefaultTabController(
      length: _labels.length,
      initialIndex: _selected,
      child: Column(
        children: [
          const PageHeader(title: '应用商店'),
          const TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(text: 'Compose 应用'),
              Tab(text: '系统工具'),
              Tab(text: 'Nix'),
            ],
          ),
          const Expanded(child: TabBarView(children: _pages)),
        ],
      ),
    );
  }
}
