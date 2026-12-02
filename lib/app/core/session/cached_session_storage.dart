import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../entitlements/plan_entitlements.dart';
import '../network/endpoint_config.dart';
import 'app_session.dart';
import 'app_user.dart';
import 'company_context.dart';

abstract interface class CachedSessionStorage {
  Future<AppSession?> readSession();

  Future<void> saveSession(AppSession session);

  Future<void> clear();
}

final cachedSessionStorageProvider = Provider<CachedSessionStorage>((ref) {
  return SharedPreferencesCachedSessionStorage();
});

class SharedPreferencesCachedSessionStorage implements CachedSessionStorage {
  static const _userIdKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.user_id';
  static const _userNameKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.user_name';
  static const _userEmailKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.user_email';
  static const _userRoleKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.user_role';
  static const _userPlatformAdminKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.user_platform_admin';
  static const _companyIdKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company_id';
  static const _companyNameKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company_name';
  static const _companyLegalNameKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company_legal_name';
  static const _companyDocumentKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company_document';
  static const _experienceRefreshKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company_experience_refresh';
  static const _onboardingEnabledKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company_onboarding_enabled';
  static const _experienceProfileKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company_experience_profile';
  static const _receiptDisplayNameKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company.receipt_display_name';
  static const _receiptDocumentKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company.receipt_document';
  static const _receiptPhoneKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company.receipt_phone';
  static const _receiptAddressKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company.receipt_address';
  static const _receiptFooterMessageKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company.receipt_footer_message';
  static const _showDocumentOnReceiptKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company.show_document_on_receipt';
  static const _showPhoneOnReceiptKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company.show_phone_on_receipt';
  static const _showAddressOnReceiptKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company.show_address_on_receipt';
  static const _showFooterMessageOnReceiptKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company.show_footer_message_on_receipt';
  static const _licensePlanKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.license_plan';
  static const _licenseStatusKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.license_status';
  static const _licenseStartsAtKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.license_starts_at';
  static const _licenseExpiresAtKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.license_expires_at';
  static const _maxDevicesKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.max_devices';
  static const _syncEnabledKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.sync_enabled';
  static const _cashBlindClosureKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company.cash_blind_closure';
  static const _cashPolicyRevisionKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.company.cash_policy_revision';
  static const _clientInstanceIdKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.client_instance_id';
  static const _membershipRoleKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.membership.role';
  static const _membershipPermissionsKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.membership.permissions';
  static const _employeeIdKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.employee.id';
  static const _employeeRoleKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.employee.role';
  static const _employeeStatusKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.employee.status';
  static const _employeePermissionsKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.employee.permissions';
  static const _entitlementsPlanKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.entitlements.plan';
  static const _entitlementsFeaturesKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.entitlements.features';
  static const _entitlementsMaxDevicesKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.entitlements.max_devices';
  static const _entitlementsMaxEmployeesKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.entitlements.max_employees';
  static const _entitlementsReportPeriodsKey =
      '${EndpointConfig.pilotSessionPrefix}session.cached.entitlements.report_periods';

  static const _allKeys = <String>[
    _experienceRefreshKey,
    _onboardingEnabledKey,
    _experienceProfileKey,
    _cashBlindClosureKey,
    _cashPolicyRevisionKey,
    _userIdKey,
    _userNameKey,
    _userEmailKey,
    _userRoleKey,
    _userPlatformAdminKey,
    _companyIdKey,
    _companyNameKey,
    _companyLegalNameKey,
    _companyDocumentKey,
    _receiptDisplayNameKey,
    _receiptDocumentKey,
    _receiptPhoneKey,
    _receiptAddressKey,
    _receiptFooterMessageKey,
    _showDocumentOnReceiptKey,
    _showPhoneOnReceiptKey,
    _showAddressOnReceiptKey,
    _showFooterMessageOnReceiptKey,
    _licensePlanKey,
    _licenseStatusKey,
    _licenseStartsAtKey,
    _licenseExpiresAtKey,
    _maxDevicesKey,
    _syncEnabledKey,
    _clientInstanceIdKey,
    _membershipRoleKey,
    _membershipPermissionsKey,
    _employeeIdKey,
    _employeeRoleKey,
    _employeeStatusKey,
    _employeePermissionsKey,
    _entitlementsPlanKey,
    _entitlementsFeaturesKey,
    _entitlementsMaxDevicesKey,
    _entitlementsMaxEmployeesKey,
    _entitlementsReportPeriodsKey,
  ];

  @override
  Future<void> clear() async {
    final preferences = await SharedPreferences.getInstance();
    for (final key in _allKeys) {
      await preferences.remove(key);
    }
  }

  @override
  Future<AppSession?> readSession() async {
    final preferences = await SharedPreferences.getInstance();
    final userId = _readString(preferences, _userIdKey);
    final companyId = _readString(preferences, _companyIdKey);
    final clientInstanceId = _readString(preferences, _clientInstanceIdKey);
    if (userId == null || companyId == null || clientInstanceId == null) {
      return null;
    }

    final companyName =
        _readString(preferences, _companyNameKey) ?? 'Empresa Tatuzin';
    return AppSession(
      scope: SessionScope.authenticatedRemote,
      user: AppUser(
        localId: null,
        remoteId: userId,
        displayName:
            _readString(preferences, _userNameKey) ?? 'Operador Tatuzin',
        email: _readString(preferences, _userEmailKey),
        roleLabel: _readString(preferences, _userRoleKey) ?? 'Operador',
        kind: AppUserKind.remoteAuthenticated,
        isPlatformAdmin: preferences.getBool(_userPlatformAdminKey) ?? false,
      ),
      company: CompanyContext(
        experienceRefreshEnabled:
            preferences.getBool(_experienceRefreshKey) ?? false,
        onboardingEnabled: preferences.getBool(_onboardingEnabledKey) ?? false,
        experienceProfile: CompanyExperienceProfile.fromValue(
          preferences.getString(_experienceProfileKey),
        ),
        localId: null,
        remoteId: companyId,
        displayName: companyName,
        legalName:
            _readString(preferences, _companyLegalNameKey) ?? companyName,
        documentNumber: _readString(preferences, _companyDocumentKey),
        licensePlan: _readString(preferences, _licensePlanKey),
        licenseStatus: _readString(preferences, _licenseStatusKey),
        licenseStartsAt: _readDateTime(preferences, _licenseStartsAtKey),
        licenseExpiresAt: _readDateTime(preferences, _licenseExpiresAtKey),
        maxDevices: preferences.getInt(_maxDevicesKey),
        syncEnabled: preferences.getBool(_syncEnabledKey) ?? false,
        cashBlindClosureEnabled:
            preferences.getBool(_cashBlindClosureKey) ?? false,
        cashPolicyRevision: preferences.getInt(_cashPolicyRevisionKey) ?? 0,
        receiptSettings: CompanyReceiptSettings(
          receiptDisplayName: _readString(preferences, _receiptDisplayNameKey),
          receiptDocument: _readString(preferences, _receiptDocumentKey),
          receiptPhone: _readString(preferences, _receiptPhoneKey),
          receiptAddress: _readString(preferences, _receiptAddressKey),
          receiptFooterMessage: _readString(
            preferences,
            _receiptFooterMessageKey,
          ),
          showDocumentOnReceipt:
              preferences.getBool(_showDocumentOnReceiptKey) ?? true,
          showPhoneOnReceipt:
              preferences.getBool(_showPhoneOnReceiptKey) ?? true,
          showAddressOnReceipt:
              preferences.getBool(_showAddressOnReceiptKey) ?? true,
          showFooterMessageOnReceipt:
              preferences.getBool(_showFooterMessageOnReceiptKey) ?? true,
        ),
        entitlements: _readEntitlements(preferences),
      ),
      startedAt: DateTime.now(),
      isOfflineFallback: true,
      clientInstanceId: clientInstanceId,
      membership: AppMembershipContext(
        role:
            _readString(preferences, _membershipRoleKey) ??
            _readString(preferences, _userRoleKey) ??
            'Operador',
        permissions: _readStringSet(preferences, _membershipPermissionsKey),
      ),
      employee: _readEmployeeContext(preferences),
    );
  }

  @override
  Future<void> saveSession(AppSession session) async {
    if (!session.hasOperationalIdentity) {
      return;
    }

    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_userIdKey, session.user.remoteId!.trim());
    await preferences.setString(_userNameKey, session.user.displayName.trim());
    await _setOptionalString(preferences, _userEmailKey, session.user.email);
    await preferences.setString(_userRoleKey, session.user.roleLabel.trim());
    await preferences.setBool(
      _userPlatformAdminKey,
      session.user.isPlatformAdmin,
    );
    await preferences.setString(
      _companyIdKey,
      session.company.remoteId!.trim(),
    );
    await preferences.setString(
      _companyNameKey,
      session.company.displayName.trim(),
    );
    await preferences.setString(
      _companyLegalNameKey,
      session.company.legalName.trim(),
    );
    await _setOptionalString(
      preferences,
      _companyDocumentKey,
      session.company.documentNumber,
    );
    await _saveReceiptSettings(preferences, session.company.receiptSettings);
    await preferences.setBool(
      _cashBlindClosureKey,
      session.company.cashBlindClosureEnabled,
    );
    await preferences.setInt(
      _cashPolicyRevisionKey,
      session.company.cashPolicyRevision,
    );
    await preferences.setBool(
      _experienceRefreshKey,
      session.company.experienceRefreshEnabled,
    );
    await preferences.setBool(
      _onboardingEnabledKey,
      session.company.onboardingEnabled,
    );
    await preferences.setString(
      _experienceProfileKey,
      session.company.experienceProfile.key,
    );
    await _setOptionalString(
      preferences,
      _licensePlanKey,
      session.company.licensePlan,
    );
    await _setOptionalString(
      preferences,
      _licenseStatusKey,
      session.company.licenseStatus,
    );
    await _setOptionalDateTime(
      preferences,
      _licenseStartsAtKey,
      session.company.licenseStartsAt,
    );
    await _setOptionalDateTime(
      preferences,
      _licenseExpiresAtKey,
      session.company.licenseExpiresAt,
    );
    final maxDevices = session.company.maxDevices;
    if (maxDevices == null) {
      await preferences.remove(_maxDevicesKey);
    } else {
      await preferences.setInt(_maxDevicesKey, maxDevices);
    }
    await preferences.setBool(_syncEnabledKey, session.company.syncEnabled);
    await preferences.setString(
      _clientInstanceIdKey,
      session.clientInstanceId!.trim(),
    );
    await _setOptionalString(
      preferences,
      _membershipRoleKey,
      session.membership?.role,
    );
    await preferences.setStringList(
      _membershipPermissionsKey,
      session.membership?.permissions.toList() ?? const <String>[],
    );
    await _saveEmployeeContext(preferences, session.employee);
    await _saveEntitlements(preferences, session.company.entitlements);
  }

  static String? _readString(SharedPreferences preferences, String key) {
    final value = preferences.getString(key)?.trim();
    if (value == null || value.isEmpty) {
      return null;
    }
    return value;
  }

  static DateTime? _readDateTime(SharedPreferences preferences, String key) {
    final value = _readString(preferences, key);
    if (value == null) {
      return null;
    }
    return DateTime.tryParse(value);
  }

  static Future<void> _setOptionalString(
    SharedPreferences preferences,
    String key,
    String? value,
  ) async {
    final normalized = value?.trim();
    if (normalized == null || normalized.isEmpty) {
      await preferences.remove(key);
      return;
    }
    await preferences.setString(key, normalized);
  }

  static Future<void> _setOptionalDateTime(
    SharedPreferences preferences,
    String key,
    DateTime? value,
  ) async {
    if (value == null) {
      await preferences.remove(key);
      return;
    }
    await preferences.setString(key, value.toIso8601String());
  }

  static Set<String> _readStringSet(SharedPreferences preferences, String key) {
    return (preferences.getStringList(key) ?? const <String>[])
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet();
  }

  static AppEmployeeContext? _readEmployeeContext(
    SharedPreferences preferences,
  ) {
    final id = _readString(preferences, _employeeIdKey);
    final role = _readString(preferences, _employeeRoleKey);
    final status = _readString(preferences, _employeeStatusKey);
    if (id == null || role == null || status == null) {
      return null;
    }
    return AppEmployeeContext(
      id: id,
      role: role,
      status: status,
      permissions: _readStringSet(preferences, _employeePermissionsKey),
    );
  }

  static Future<void> _saveEmployeeContext(
    SharedPreferences preferences,
    AppEmployeeContext? employee,
  ) async {
    if (employee == null) {
      await preferences.remove(_employeeIdKey);
      await preferences.remove(_employeeRoleKey);
      await preferences.remove(_employeeStatusKey);
      await preferences.remove(_employeePermissionsKey);
      return;
    }
    await preferences.setString(_employeeIdKey, employee.id.trim());
    await preferences.setString(_employeeRoleKey, employee.role.trim());
    await preferences.setString(_employeeStatusKey, employee.status.trim());
    await preferences.setStringList(
      _employeePermissionsKey,
      employee.permissions.toList(),
    );
  }

  static Future<void> _saveReceiptSettings(
    SharedPreferences preferences,
    CompanyReceiptSettings settings,
  ) async {
    await _setOptionalString(
      preferences,
      _receiptDisplayNameKey,
      settings.receiptDisplayName,
    );
    await _setOptionalString(
      preferences,
      _receiptDocumentKey,
      settings.receiptDocument,
    );
    await _setOptionalString(
      preferences,
      _receiptPhoneKey,
      settings.receiptPhone,
    );
    await _setOptionalString(
      preferences,
      _receiptAddressKey,
      settings.receiptAddress,
    );
    await _setOptionalString(
      preferences,
      _receiptFooterMessageKey,
      settings.receiptFooterMessage,
    );
    await preferences.setBool(
      _showDocumentOnReceiptKey,
      settings.showDocumentOnReceipt,
    );
    await preferences.setBool(
      _showPhoneOnReceiptKey,
      settings.showPhoneOnReceipt,
    );
    await preferences.setBool(
      _showAddressOnReceiptKey,
      settings.showAddressOnReceipt,
    );
    await preferences.setBool(
      _showFooterMessageOnReceiptKey,
      settings.showFooterMessageOnReceipt,
    );
  }

  static PlanEntitlements _readEntitlements(SharedPreferences preferences) {
    final plan = _readString(preferences, _entitlementsPlanKey);
    final enabledFeatureKeys =
        preferences.getStringList(_entitlementsFeaturesKey) ?? const <String>[];
    final reportPeriodKeys =
        preferences.getStringList(_entitlementsReportPeriodsKey) ??
        const <String>[];
    if (plan == null &&
        enabledFeatureKeys.isEmpty &&
        reportPeriodKeys.isEmpty) {
      return PlanEntitlements.freeFallback();
    }

    final features = <String, bool>{
      for (final featureKey in enabledFeatureKeys) featureKey: true,
    };
    return PlanEntitlements.fromJson(<String, dynamic>{
      'plan': plan,
      'features': features,
      'limits': <String, dynamic>{
        'maxDevices': preferences.getInt(_entitlementsMaxDevicesKey),
        'maxEmployees': preferences.getInt(_entitlementsMaxEmployeesKey),
        'reportPeriods': reportPeriodKeys,
      },
    });
  }

  static Future<void> _saveEntitlements(
    SharedPreferences preferences,
    PlanEntitlements entitlements,
  ) async {
    await preferences.setString(_entitlementsPlanKey, entitlements.plan.key);
    await preferences.setStringList(
      _entitlementsFeaturesKey,
      entitlements.features.map((feature) => feature.key).toList(),
    );
    await preferences.setInt(
      _entitlementsMaxDevicesKey,
      entitlements.limits.maxDevices,
    );
    await preferences.setInt(
      _entitlementsMaxEmployeesKey,
      entitlements.limits.maxEmployees,
    );
    await preferences.setStringList(
      _entitlementsReportPeriodsKey,
      entitlements.limits.reportPeriods.map((period) => period.key).toList(),
    );
  }
}
