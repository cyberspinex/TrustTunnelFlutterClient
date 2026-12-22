import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:trusttunnel/common/assets/asset_icons.dart';
import 'package:trusttunnel/common/extensions/context_extensions.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/data/model/routing_profile.dart';
import 'package:trusttunnel/feature/routing/app_vpn/app_vpn_screen.dart';
import 'package:trusttunnel/feature/routing/routing/widgets/routing_card.dart';
import 'package:trusttunnel/feature/routing/routing/widgets/scope/routing_scope.dart';
import 'package:trusttunnel/feature/routing/routing/widgets/scope/routing_scope_aspect.dart';
import 'package:trusttunnel/feature/routing/routing_details/widgets/routing_details_screen.dart';
import 'package:trusttunnel/widgets/buttons/custom_floating_action_button.dart';
import 'package:trusttunnel/widgets/custom_app_bar.dart';
import 'package:trusttunnel/widgets/scaffold_wrapper.dart';

class RoutingScreenView extends StatefulWidget {
  const RoutingScreenView({super.key, this.showBack = false});

  final bool showBack;

  @override
  State<RoutingScreenView> createState() => _RoutingScreenViewState();
}

class _RoutingScreenViewState extends State<RoutingScreenView> {
  late List<RoutingProfile> _routingProfiles;

  @override
  void initState() {
    super.initState();
    _routingProfiles = RoutingScope.controllerOf(
      context,
      listen: false,
    ).routingList;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routingProfiles = RoutingScope.controllerOf(
      context,
      aspect: RoutingScopeAspect.profiles,
    ).routingList;
  }

  @override
  Widget build(BuildContext context) => ScaffoldWrapper(
    child: ScaffoldMessenger(
      child: Scaffold(
        appBar: CustomAppBar(
          title: context.ln.routing,
          leadingIconType: widget.showBack ? AppBarLeadingIconType.back : null,
        ),
        body: ListView.builder(
          itemBuilder: (context, index) {
            if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
              if (index == 0) {
                return ListTile(
                  title: Text(context.ln.appVpnTitle),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push(const AppVpnScreen()),
                );
              }
              index--;
            }
            return Column(
              children: [
                RoutingCard(routingProfile: _routingProfiles[index]),
                index == _routingProfiles.length - 1 ? const SizedBox(height: 80) : const Divider(),
              ],
            );
          },
          itemCount: _routingProfiles.length + (!kIsWeb && defaultTargetPlatform == TargetPlatform.android ? 1 : 0),
        ),
        floatingActionButton: Builder(
          builder: (context) => CustomFloatingActionButton.extended(
            icon: AssetIcons.add,
            onPressed: () => _pushRoutingProfileDetailsScreen(context),
            label: context.ln.addProfile,
          ),
        ),
      ),
    ),
  );

  void _pushRoutingProfileDetailsScreen(BuildContext context) async {
    await context.push(const RoutingDetailsScreen());

    if (context.mounted) {
      RoutingScope.controllerOf(context, listen: false).fetchProfiles();
    }
  }
}
