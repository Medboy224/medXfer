/// Open-source licenses screen in V4 styling, crediting both the Go core and Flutter UI (#482).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../about/about.dart';
import '../../l10n/app_localizations.dart';
import '../../theme.dart';

typedef _PackageLicenses = ({String name, List<LicenseEntry> entries});

/// Displays app technology credits (Go core and Flutter UI) and every bundled open-source
/// license registered in [LicenseRegistry].
class LicensesScreen extends StatefulWidget {
  const LicensesScreen({super.key});

  @override
  State<LicensesScreen> createState() => _LicensesScreenState();
}

class _LicensesScreenState extends State<LicensesScreen> {
  List<_PackageLicenses>? _packages;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final byPackage = <String, List<LicenseEntry>>{};
    await for (final entry in LicenseRegistry.licenses) {
      for (final pkg in entry.packages) {
        (byPackage[pkg] ??= []).add(entry);
      }
    }
    final names = byPackage.keys.toList()
      ..sort((a, b) {
        if (a == 'medXfer' && b != 'medXfer') return -1;
        if (b == 'medXfer' && a != 'medXfer') return 1;
        return a.toLowerCase().compareTo(b.toLowerCase());
      });
    if (!mounted) return;
    setState(() {
      _packages = [for (final name in names) (name: name, entries: byPackage[name]!)];
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = context.colors;
    final packages = _packages;
    return Scaffold(
      appBar: AppBar(title: Text(l.aboutLicenses)),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Container(
                key: const Key('licenses-header'),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(cardRadius),
                  border: Border.all(color: c.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          l.appTitle,
                          style: titleStyle(22, weight: FontWeight.w900, color: c.text).copyWith(fontStyle: FontStyle.italic),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(color: c.section, borderRadius: BorderRadius.circular(999)),
                          child: Text(appVersionLabel, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.accent)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      l.aboutPoweredBy,
                      key: const Key('licenses-powered-by'),
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.text),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _TechBadge(key: const Key('licenses-tech-go'), icon: Icons.memory_rounded, label: l.aboutTechGo),
                        _TechBadge(key: const Key('licenses-tech-flutter'), icon: Icons.devices_rounded, label: l.aboutTechFlutter),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(appLegalese, style: TextStyle(fontSize: 12, color: c.muted)),
                  ],
                ),
              ),
            ),
          ),
          if (packages == null)
            const SliverFillRemaining(hasScrollBody: false, child: Center(child: CircularProgressIndicator()))
          else ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                child: Text(l.licensesComponents(packages.length), style: titleStyle(15)),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              sliver: SliverList.separated(
                itemCount: packages.length,
                separatorBuilder: (_, _) => const SizedBox(height: 6),
                itemBuilder: (context, index) {
                  final pkg = packages[index];
                  return Material(
                    color: c.surface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(controlRadius),
                      side: BorderSide(color: c.border),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      key: ValueKey('license-pkg-${pkg.name}'),
                      title: Text(pkg.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(l.licenseCount(pkg.entries.length), style: TextStyle(fontSize: 12, color: c.muted)),
                      trailing: Icon(Icons.chevron_right_rounded, color: c.muted),
                      onTap: () => unawaited(
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => _PackageLicensesScreen(packageName: pkg.name, entries: pkg.entries)),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TechBadge extends StatelessWidget {
  const _TechBadge({super.key, required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: c.section,
        borderRadius: BorderRadius.circular(controlRadius),
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: c.accent),
          const SizedBox(width: 6),
          Flexible(
            child: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text)),
          ),
        ],
      ),
    );
  }
}

class _PackageLicensesScreen extends StatelessWidget {
  const _PackageLicensesScreen({required this.packageName, required this.entries});

  final String packageName;
  final List<LicenseEntry> entries;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(title: Text(packageName)),
      body: SelectionArea(
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          itemCount: entries.length,
          separatorBuilder: (_, _) => Padding(padding: const EdgeInsets.symmetric(vertical: 16), child: Divider(color: c.border)),
          itemBuilder: (context, index) {
            final paragraphs = entries[index].paragraphs.toList();
            return Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(cardRadius),
                border: Border.all(color: c.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final p in paragraphs)
                    Padding(
                      padding: p.indent == LicenseParagraph.centeredIndent
                          ? const EdgeInsets.only(top: 12, bottom: 4)
                          : EdgeInsets.only(top: 8, left: p.indent * 16.0),
                      child: Text(
                        p.text,
                        textAlign: p.indent == LicenseParagraph.centeredIndent ? TextAlign.center : TextAlign.start,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.45,
                          fontWeight: p.indent == LicenseParagraph.centeredIndent ? FontWeight.w700 : FontWeight.w400,
                          color: c.text,
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
