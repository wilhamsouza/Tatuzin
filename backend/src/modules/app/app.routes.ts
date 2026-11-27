import { CustomerCreditLedgerService } from '../customers/customer-credit-ledger.service';
import { LegacyCashRecoveryService, legacyCashReviewSchema } from '../cash/legacy-cash-recovery.service';
import { FinancialAdjustmentsService, financialAdjustmentSchema } from '../cash/financial-adjustments.service';
import { ManagedSaleCancellationService, managedSaleCancellationSchema } from '../sales/managed-sale-cancellation.service';
import { conflictCreditReversalSchema, reverseConflictCredit } from '../fiado/fiado-conflict-credit';
import { requireFinancialReview } from '../cash/cash-financial-review';
import { FiadoReversalService, fiadoReversalSchema, fiadoCancellationSchema } from '../fiado/fiado-reversal.service';
import { FiadoConflictService, fiadoConflictQuerySchema, fiadoConflictResolutionSchema } from '../fiado/fiado-conflict.service';
import { CashWorkspaceService, workspaceOpenSchema, workspaceJoinSchema, workspaceCloseSchema, workspaceAckSchema, exceptionalClosureSchema } from "../cash/cash-workspace.service";
import { z } from "zod";
import { Router } from 'express';

import {
  requireAppContext,
  requireTenantOperational,
} from '../../shared/http/auth-middleware';
import { asyncHandler } from '../../shared/http/async-handler';
import { validateBody, validateQuery } from '../../shared/http/validate';
import { appSnapshotQuerySchema } from '../sync/sync.schemas';
import { AppBootstrapService } from './app-bootstrap.service';
import { AppContextService } from './app-context.service';
import { AppSnapshotService } from './app-snapshot.service';
import { deviceRegisterSchema } from './app.schemas';
import { companyReceiptSettingsPatchSchema } from './company-settings.schemas';
import { CompanySettingsService } from './company-settings.service';
import { CompanyDeviceService } from './company-device.service';
import { CompanyOnboardingService } from './company-onboarding.service';

const appBootstrapService = new AppBootstrapService();
const appContextService = new AppContextService();
const appSnapshotService = new AppSnapshotService();
const companySettingsService = new CompanySettingsService();
const companyDeviceService = new CompanyDeviceService();
const companyOnboardingService = new CompanyOnboardingService();

export const appRouter = Router();

appRouter.post('/onboarding/reconcile', requireAppContext,
  asyncHandler(async (request, response) => {
    response.json(await companyOnboardingService.reconcile(request.appContext!));
  }));

appRouter.post(
  '/device',
  requireTenantOperational,
  validateBody(deviceRegisterSchema),
  asyncHandler(async (request, response) => {
    const auth = request.auth!;
    const device = await companyDeviceService.resolveForAuthenticatedUser({
      userId: auth.userId,
      companyId: auth.companyId,
      membershipId: auth.membershipId,
      membershipRole: auth.membershipRole,
      clientInstanceId: request.body.clientInstanceId,
      deviceLabel: request.body.deviceLabel,
      platform: request.body.platform,
      appVersion: request.body.appVersion,
    });

    response.json({
      device: {
        id: device.id,
        clientInstanceId: device.clientInstanceId,
        status: device.status,
        deviceLabel: device.deviceLabel,
        platform: device.platform,
        appVersion: device.appVersion,
        lastSeenAt: device.lastSeenAt,
      },
    });
  }),
);

appRouter.get(
  '/bootstrap',
  requireAppContext,
  asyncHandler(async (request, response) => {
    const payload = appBootstrapService.buildPayload(request.appContext!);
    appContextService.logBootstrapOutcome({
      appContext: request.appContext!,
    });
    response.json(payload);
  }),
);

appRouter.get(
  '/company/settings',
  requireAppContext,
  asyncHandler(async (request, response) => {
    response.json(
      await companySettingsService.getReceiptSettings(request.appContext!),
    );
  }),
);

appRouter.patch(
  '/company/settings',
  requireAppContext,
  validateBody(companyReceiptSettingsPatchSchema),
  asyncHandler(async (request, response) => {
    response.json(
      await companySettingsService.updateReceiptSettings(
        request.appContext!,
        request.body,
      ),
    );
  }),
);

appRouter.get(
  '/snapshot',
  requireAppContext,
  validateQuery(appSnapshotQuerySchema),
  asyncHandler(async (request, response) => {
    const payload = await appSnapshotService.buildSnapshot({
      context: request.appContext!,
      features: (request.query as unknown as { features: string[] }).features,
    });
    response.json(payload);
  }),
);

const cashWorkspaceService = new CashWorkspaceService();
appRouter.post('/cash/sessions/:uuid/closure-requests/:requestId/close-exceptionally',
  requireAppContext, validateBody(exceptionalClosureSchema), asyncHandler(async (request, response) => {
    response.json(await cashWorkspaceService.closeExceptionally(request.appContext!, cashUuid(request.params.uuid),
      cashUuid(request.params.requestId), request.body));
  }));

const fiadoConflicts = new FiadoConflictService();
const fiadoReversals = new FiadoReversalService();
const managedSaleCancellation = new ManagedSaleCancellationService();
const financialAdjustments = new FinancialAdjustmentsService();
const legacyCashRecovery = new LegacyCashRecoveryService();
const centralCredit = new CustomerCreditLedgerService();
const creditOpeningSchema = z.object({
  operationId: z.string().uuid(), openingBalanceCents: z.number().int().min(0).max(2147483647),
  reason: z.string().trim().min(8).max(280), evidenceReference: z.string().trim().min(1).max(180),
}).strict();

appRouter.post('/customers/:uuid/central-credit/open', requireAppContext, validateBody(creditOpeningSchema),
  asyncHandler(async (request, response) => {
    const body = creditOpeningSchema.parse(request.body);
    response.json(await centralCredit.initialize(request.appContext!, {
      customerLocalUuid: cashBusinessId(request.params.uuid), operationId: body.operationId,
      openingBalanceCents: body.openingBalanceCents, reason: `${body.reason} (evidência ${body.evidenceReference})`,
    }));
  }));

appRouter.post('/cash/legacy-sessions/:uuid/review', requireAppContext, validateBody(legacyCashReviewSchema),
  asyncHandler(async (request, response) => {
    response.json(await legacyCashRecovery.review(request.appContext!, cashBusinessId(request.params.uuid), request.body));
  }));

appRouter.post('/cash/financial-adjustments', requireAppContext, validateBody(financialAdjustmentSchema),
  asyncHandler(async (request, response) => {
    response.json(await financialAdjustments.append(request.appContext!, request.body));
  }));

appRouter.get('/cash/sales/:uuid/cancellation', requireAppContext, asyncHandler(async (request, response) => {
  response.json(await managedSaleCancellation.preview(request.appContext!, cashBusinessId(request.params.uuid)));
}));

appRouter.post('/cash/sales/:uuid/cancel', requireAppContext, validateBody(managedSaleCancellationSchema),
  asyncHandler(async (request, response) => {
    response.json(await managedSaleCancellation.cancel(request.appContext!, cashBusinessId(request.params.uuid), request.body));
  }));

appRouter.post('/cash/fiado-sales/:uuid/cancel', requireAppContext, validateBody(fiadoCancellationSchema),
  asyncHandler(async (request, response) => {
    response.json(await fiadoReversals.cancelUnpaidSale(request.appContext!, cashBusinessId(request.params.uuid), request.body));
  }));

appRouter.post('/cash/fiado-payments/:uuid/reverse', requireAppContext, validateBody(fiadoReversalSchema),
  asyncHandler(async (request, response) => {
    response.json(await fiadoReversals.reverse(request.appContext!, cashBusinessId(request.params.uuid), request.body));
  }));


appRouter.get('/cash/fiado-conflicts', requireAppContext, validateQuery(fiadoConflictQuerySchema),
  asyncHandler(async (request, response) => {
    response.json(await fiadoConflicts.list(request.appContext!, fiadoConflictQuerySchema.parse(request.query)));
  }));

appRouter.post('/cash/fiado-conflicts/:id/reverse-credit', requireAppContext, validateBody(conflictCreditReversalSchema),
  asyncHandler(async (request, response) => {
    requireFinancialReview(request.appContext!);
    response.json(await reverseConflictCredit(request.appContext!, cashUuid(request.params.id), request.body));
  }));

appRouter.post('/cash/fiado-conflicts/:id/resolve', requireAppContext, validateBody(fiadoConflictResolutionSchema),
  asyncHandler(async (request, response) => {
    response.json(await fiadoConflicts.resolve(request.appContext!, cashUuid(request.params.id), request.body));
  }));

const cashBusinessId = (value: unknown) => z.string().trim().min(1).max(160).parse(value);
const cashUuid = (value: unknown) => z.string().uuid().parse(value);
appRouter.get('/cash/workspace', requireAppContext, asyncHandler(async(request,response)=>{
  const sessionUuid = request.query.sessionUuid;
  response.json(await cashWorkspaceService.get(request.appContext!,
    sessionUuid === undefined ? undefined : {localUuid: cashUuid(sessionUuid)}));
}));
appRouter.post('/cash/sessions/open', requireAppContext, validateBody(workspaceOpenSchema), asyncHandler(async(request,response)=>{response.json(await cashWorkspaceService.open(request.appContext!,request.body));}));
appRouter.post('/cash/sessions/:uuid/join', requireAppContext, validateBody(workspaceJoinSchema), asyncHandler(async(request,response)=>{response.json(await cashWorkspaceService.join(request.appContext!,cashUuid(request.params.uuid),request.body));}));
appRouter.post('/cash/sessions/:uuid/closure-requests', requireAppContext, validateBody(workspaceCloseSchema), asyncHandler(async(request,response)=>{response.json(await cashWorkspaceService.requestClosure(request.appContext!,cashUuid(request.params.uuid),request.body));}));
appRouter.post('/cash/sessions/:uuid/closure-requests/:requestId/ack', requireAppContext, validateBody(workspaceAckSchema), asyncHandler(async(request,response)=>{response.json(await cashWorkspaceService.acknowledge(request.appContext!,cashUuid(request.params.uuid),cashUuid(request.params.requestId),request.body));}));
appRouter.post('/cash/sessions/:uuid/closure-requests/:requestId/reconfirm', requireAppContext, validateBody(workspaceCloseSchema), asyncHandler(async(request,response)=>{response.json(await cashWorkspaceService.requestClosure(request.appContext!,cashUuid(request.params.uuid),request.body,cashUuid(request.params.requestId)));}));
