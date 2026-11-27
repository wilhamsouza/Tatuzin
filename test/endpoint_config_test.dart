import 'package:tatuzin/app/core/network/endpoint_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('EndpointConfig', () {
    test('fixa a API oficial em release e ignora override de build', () {
      final baseUrl = EndpointConfig.resolveBuildBaseUrl(
        isReleaseBuild: true,
        configuredBaseUrl: 'http://localhost:4000',
      );

      expect(baseUrl, EndpointConfig.productionResolvedBaseUrl);
      expect(EndpointConfig.productionApiUrl, 'https://api.tatuzin.com.br/api');
      expect(
        EndpointConfig(
          baseUrl: baseUrl,
          apiVersion: EndpointConfig.defaultApiVersion,
        ).uriFor('/health')?.toString(),
        'https://api.tatuzin.com.br/api/health',
      );
    });

    test('piloto release aceita túnel ou HTTPS isolado e falha fechado', () {
      String resolve(String url) => EndpointConfig.resolveBuildBaseUrl(
        configuredBaseUrl: url,
        isReleaseBuild: true,
        pilotBuild: true,
        officialPilotBuild: false,
      );
      expect(
        resolve('http://127.0.0.1:45870/api/'),
        EndpointConfig.pilotTunnelBaseUrl,
      );
      expect(
        resolve('https://isolated.example.invalid/api/'),
        'https://isolated.example.invalid',
      );
      for (final url in [
        '',
        EndpointConfig.productionApiUrl,
        'https://API.TATUZIN.COM.BR.',
        'https://app.tatuzin.com.br',
        'http://192.168.1.2:45870',
        'http://127.0.0.1:4000',
        'https://user@isolated.example.invalid',
        'https://isolated.example.invalid?host=tatuzin.com.br',
      ]) {
        expect(() => resolve(url), throwsStateError, reason: url);
      }
    });

    test('piloto oficial exige opt-in e restringe o endpoint', () {
      String resolve(String url, {bool pilotBuild = true}) =>
          EndpointConfig.resolveBuildBaseUrl(
            configuredBaseUrl: url,
            isReleaseBuild: true,
            pilotBuild: pilotBuild,
            officialPilotBuild: true,
          );
      expect(
        resolve(EndpointConfig.productionApiUrl),
        EndpointConfig.productionBaseUrl,
      );
      expect(
        () => resolve(EndpointConfig.productionApiUrl, pilotBuild: false),
        throwsStateError,
      );
      for (final url in [
        '',
        EndpointConfig.pilotTunnelBaseUrl,
        'https://isolated.example.invalid/api',
        'https://api.tatuzin.com.br:444/api',
        'https://api.tatuzin.com.br/api?foo=bar',
      ]) {
        expect(() => resolve(url), throwsStateError, reason: url);
      }
    });

    test('usa a API oficial no fallback de debug', () {
      final baseUrl = EndpointConfig.resolveBuildBaseUrl(isReleaseBuild: false);

      expect(baseUrl, EndpointConfig.productionResolvedBaseUrl);
    });

    test(
      'permite endpoint local apenas por dart-define explicito em debug',
      () {
        final baseUrl = EndpointConfig.resolveBuildBaseUrl(
          isReleaseBuild: false,
          configuredBaseUrl: EndpointConfig.localDevelopmentBaseUrl,
        );

        expect(baseUrl, EndpointConfig.localDevelopmentBaseUrl);
      },
    );

    test('remove o prefixo /api de uma base ja configurada', () {
      final normalized = EndpointConfig.normalizeBaseUrl(
        'https://api.tatuzin.com.br/api/',
        apiVersion: EndpointConfig.defaultApiVersion,
      );

      expect(normalized, 'https://api.tatuzin.com.br');
    });

    test('monta a URL final com /api apenas uma vez', () {
      const config = EndpointConfig(
        baseUrl: 'https://api.tatuzin.com.br',
        apiVersion: EndpointConfig.defaultApiVersion,
      );

      expect(
        config.uriFor('/categories')?.toString(),
        'https://api.tatuzin.com.br/api/categories',
      );
    });

    test('detecta endpoints locais e de rede privada', () {
      expect(
        EndpointConfig.isLocalNetworkBaseUrl('http://localhost:4000'),
        isTrue,
      );
      expect(
        EndpointConfig.isLocalNetworkBaseUrl('http://10.0.2.2:4000'),
        isTrue,
      );
      expect(
        EndpointConfig.isLocalNetworkBaseUrl('http://192.168.0.15:4000'),
        isTrue,
      );
      expect(
        EndpointConfig.isLocalNetworkBaseUrl('https://api.tatuzin.com.br'),
        isFalse,
      );
    });
  });
}
