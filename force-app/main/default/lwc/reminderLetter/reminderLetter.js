import { LightningElement, api } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';

import getEligiblePaymentSchedulesForReminder from '@salesforce/apex/OpportunityPaymentScheduleController.getEligiblePaymentSchedulesForReminder';
import updateSendInterestForFirstReminder from '@salesforce/apex/OpportunityPaymentScheduleController.updateSendInterestForFirstReminder';
import getProjectsForReminder from '@salesforce/apex/OpportunityPaymentScheduleController.getProjectsForReminder';
import getPaymentScheduleMastersForReminder from '@salesforce/apex/OpportunityPaymentScheduleController.getPaymentScheduleMastersForReminder';
import generateAndSend from '@salesforce/apex/DocGenBulk.generateAndSend';
export default class ReminderLetter extends NavigationMixin(LightningElement) {

    @api recordId;

    schedules = [];
    displayedSchedules = [];
    isSubmitting = false;
    error;
    isLoading = false;
    pendingPaginationInit = false;
    selectedScheduleIds = [];

    pageSize = 10;

    projectOptions = [
        { label: 'All Projects', value: '' }
    ];

    selectedProjectId = '';

    masterOptions = [
        { label: 'All Payment Schedule Masters', value: '' }
    ];

    selectedMasterId = '';

    connectedCallback() {
        this.initializeData();
    }

    async initializeData() {
        this.isLoading = true;

        try {
            await Promise.all([
                this.loadProjects(),
                this.loadPaymentScheduleMasters(null)
            ]);

            await this.loadSchedules();

        } catch (error) {
            this.showError(error, 'Unable to initialize First Reminder.');
        } finally {
            this.isLoading = false;
        }
    }

    async loadProjects() {
        const projects = await getProjectsForReminder();

        this.projectOptions = [
            { label: 'All Projects', value: '' },
            ...projects
        ];
    }

    async loadPaymentScheduleMasters(projectId) {
        const masters = await getPaymentScheduleMastersForReminder({
            projectId: projectId || null
        });

        this.masterOptions = [
            { label: 'All Payment Schedule Masters', value: '' },
            ...masters
        ];
    }

    async loadSchedules() {
        this.isLoading = true;
        this.error = undefined;

        try {
            const result = await getEligiblePaymentSchedulesForReminder({
                opportunityId: this.recordId || null,
                projectId: this.selectedProjectId || null,
                paymentScheduleMasterId: this.selectedMasterId || null
            });

           this.schedules = result.map(item => ({
            ...item,
            opportunityUrl: item.OpportunityId
                ? '/' + item.OpportunityId : null,
            projectUrl: item.ProjectId
                ? '/' + item.ProjectId : null,
            unitUrl: item.UnitId
                ? '/' + item.UnitId : null,
            paymentScheduleUrl: '/' + item.Id,
            sendInterestForFirstReminder:
                item.sendInterestForFirstReminder === true,
            isSelected: this.selectedScheduleIds.includes(item.Id),
            isGenerateDisabled: false
        }));

            this.selectedScheduleIds =
                this.selectedScheduleIds.filter(id =>
                    this.schedules.some(item => item.Id === id)
                );

            this.initializePagination();

        } catch (error) {
            this.error = error.body?.message ||
                error.message ||
                'Unable to load Payment Schedules.';

            this.schedules = [];
            this.displayedSchedules = [];

        } finally {
            this.isLoading = false;
        }
    }

    initializePagination() {
        const pagination = this.template.querySelector(
            'c-custom-pagination-comp'
        );

        if (pagination) {
            pagination.list = this.schedules;
            pagination.setPagination(this.pageSize);
        } else {
            this.displayedSchedules = this.schedules.map(
                (item, index) => ({
                    ...item,
                    serialNumber: index + 1
                })
            );
        }
    }

    async handleProjectChange(event) {
        this.selectedProjectId = event.detail.value;
        this.selectedMasterId = '';

        this.selectedScheduleIds = [];

        try {
            await this.loadPaymentScheduleMasters(
                this.selectedProjectId
            );

            await this.loadSchedules();

        } catch (error) {
            this.showError(error, 'Unable to filter projects.');
        }
    }

    async handleMasterChange(event) {
        this.selectedMasterId = event.detail.value;
        this.selectedScheduleIds = [];

        await this.loadSchedules();
    }

    get hasSchedules() {
        return this.schedules.length > 0;
    }

    get showEmptyMessage() {
        return !this.isLoading &&
            !this.error &&
            !this.hasSchedules;
    }

    get isAllSelected() {
        return this.schedules.length > 0 &&
            this.schedules.every(item =>
                this.selectedScheduleIds.includes(item.Id)
            );
    }

    get isAllInterestSelected() {
        return this.displayedSchedules.length > 0 &&
            this.displayedSchedules.every(item =>
                item.sendInterestForFirstReminder === true
            );
    }

    get isSendDisabled() {
        return this.selectedScheduleIds.length < 2 || this.isSubmitting;
    }
    get tableRows() {
        const isBulkMode = this.selectedScheduleIds.length >= 2;
        const selectedIds = new Set(this.selectedScheduleIds);

        return this.displayedSchedules.map(item => ({
            ...item,
            disableGenerate:
                item.isGenerateDisabled ||
                (isBulkMode && selectedIds.has(item.Id))
        }));
    }

    handlePageChanged(event) {
        const records = event.detail.recordToDisplay || [];
        const currentPage =
            parseInt(event.detail.curPage, 10) || 1;

        const latest = new Map(
            this.schedules.map(item => [item.Id, item])
        );

        this.displayedSchedules = records.map((item, index) => ({
            ...(latest.get(item.Id) || item),
            serialNumber:
                (currentPage - 1) * this.pageSize + index + 1,
            isSelected: this.selectedScheduleIds.includes(item.Id)
        }));
    }

    handleRowSelection(event) {
        const scheduleId = event.target.dataset.id;
        const isChecked = event.target.checked;

        if (isChecked) {
            if (!this.selectedScheduleIds.includes(scheduleId)) {
                this.selectedScheduleIds = [
                    ...this.selectedScheduleIds,
                    scheduleId
                ];
            }
        } else {
            this.selectedScheduleIds =
                this.selectedScheduleIds.filter(
                    id => id !== scheduleId
                );
        }

        this.displayedSchedules = this.displayedSchedules.map(
            item => ({
                ...item,
                isSelected: item.Id === scheduleId
                    ? isChecked
                    : item.isSelected
            })
        );
    }

    handleSelectAll(event) {
        const isChecked = event.target.checked;

        this.selectedScheduleIds = isChecked
            ? this.schedules.map(item => item.Id)
            : [];

        this.displayedSchedules = this.displayedSchedules.map(
            item => ({
                ...item,
                isSelected: isChecked
            })
        );
    }

    updateInterestUI(scheduleIds, isChecked) {
        const selectedIds = new Set(scheduleIds);

        this.schedules = this.schedules.map(item => ({
            ...item,
            sendInterestForFirstReminder:
                selectedIds.has(item.Id)
                    ? isChecked
                    : item.sendInterestForFirstReminder
        }));

        this.displayedSchedules =
            this.displayedSchedules.map(item => ({
                ...item,
                sendInterestForFirstReminder:
                    selectedIds.has(item.Id)
                        ? isChecked
                        : item.sendInterestForFirstReminder
            }));
    }

    async saveInterestUpdates(scheduleIds, isChecked) {
        const interestUpdates = {};

        scheduleIds.forEach(scheduleId => {
            interestUpdates[scheduleId] = isChecked;
        });

        await updateSendInterestForFirstReminder({
            interestUpdates
        });
    }

    handleSendInterestChange(event) {
        this.updateInterestUI([event.target.dataset.id], event.target.checked);
        }

    handleSelectAllInterest(event) {
        this.updateInterestUI(this.schedules.map(item => item.Id), event.target.checked);
    }

   handleViewLetter(event) {
    debugger
        const opportunityId = this.recordId || event.currentTarget.dataset.opportunityId;

        const paymentScheduleId = event.currentTarget.dataset.scheduleId;

        if (!opportunityId || !paymentScheduleId) {
            this.showToast('Error','Opportunity ID or Payment Schedule ID is missing.','error' );
            return;
        }

        const selectedSchedule = this.schedules.find( item => item.Id === paymentScheduleId );
        if (!selectedSchedule) {
            this.showToast('Error', 'Selected Payment Schedule was not found.','error');
            return;
        }

        const interestSelection = {};
        this.schedules
            .filter(item => item.OpportunityId === opportunityId)
            .forEach(item => {interestSelection[item.Id] = item.sendInterestForFirstReminder === true; });

        console.log('Opening First Reminder Quick Action:', {opportunityId, paymentScheduleId,  interestSelection  });
        this[NavigationMixin.Navigate]({
            type: 'standard__quickAction',
            attributes: {
                apiName: 'Opportunity.Tranche_1st_Reminder_letter'
            },
            state: {
                recordId: opportunityId,
                c__paymentScheduleId: paymentScheduleId,
                c__interestSelection: JSON.stringify(interestSelection)
            }
        });
    }

    async handleRefresh() {
        await this.loadSchedules();
    }

     async handleSendTrancheLetters() {
        this.isSubmitting = true;

        const selectedIds = [...this.selectedScheduleIds];

        const requests = this.schedules
            .filter(item => selectedIds.includes(item.Id))
            .map(item => ({
                recordId: item.OpportunityId,
                configKey: 'Tranche_Call_1_Reminder',
                paymentScheduleId: item.Id,
                interestSelectionJson: JSON.stringify({
                    [item.Id]: item.sendInterestForFirstReminder === true
                })
            }));

        try {
            await generateAndSend({
                requestsJson: JSON.stringify(requests)
            });

            // Disable Generate 1st Reminder for successfully submitted records
            this.schedules = this.schedules.map(item => ({
                ...item,
                isGenerateDisabled: selectedIds.includes(item.Id)
                    ? true
                    : item.isGenerateDisabled,
                isSelected: false
            }));

            this.displayedSchedules = this.displayedSchedules.map(item => ({
                ...item,
                isGenerateDisabled: selectedIds.includes(item.Id)
                    ? true
                    : item.isGenerateDisabled,
                isSelected: false
            }));

            this.selectedScheduleIds = [];

            this.showToast(
                'Started',
                `${requests.length} letter(s) are being generated.`,
                'success'
            );

        } catch (error) {
            this.showToast(
                'Could not start',
                error.body?.message || error.message,
                'error'
            );
        } finally {
            this.isSubmitting = false;
        }
    }

    showToast(title, message, variant) {
        this.dispatchEvent(
            new ShowToastEvent({
                title,
                message,
                variant
            })
        );
    }

    showError(error, defaultMessage) {
        const message =
            error?.body?.message ||
            error?.message ||
            defaultMessage;

        this.showToast('Error', message, 'error');
    }
}