import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'screens/home_screen.dart';
import 'services/config_service.dart';
import 'services/database_service.dart';
import 'services/geocoding_service.dart';
import 'services/location_service.dart';

const SystemUiOverlayStyle _appSystemUiOverlayStyle = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.dark,
  statusBarBrightness: Brightness.light,
  systemNavigationBarColor: Colors.transparent,
  systemNavigationBarIconBrightness: Brightness.dark,
  systemNavigationBarDividerColor: Colors.transparent,
  systemNavigationBarContrastEnforced: true,
);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(_appSystemUiOverlayStyle);
  runApp(const RadarAlimentarApp());
}

class RadarAlimentarApp extends StatelessWidget {
  const RadarAlimentarApp({
    super.key,
    this.databaseService,
    this.locationService,
    this.geocodingService,
    this.configService,
  });

  final DatabaseService? databaseService;
  final LocationService? locationService;
  final GeocodingService? geocodingService;
  final ConfigService? configService;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Radar Alimentar',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2E7D32),
          brightness: Brightness.light,
        ),
        appBarTheme: const AppBarTheme(
          centerTitle: false,
          elevation: 0,
          systemOverlayStyle: _appSystemUiOverlayStyle,
        ),
      ),
      home: HomeScreen(
        databaseService: databaseService,
        locationService: locationService,
        geocodingService: geocodingService,
        configService: configService,
      ),
    );
  }
}
