import { LightningElement } from 'lwc';
import { loadScript } from 'lightning/platformResourceLoader';
import CHART_JS from '@salesforce/resourceUrl/ChartJs';
import getSalesPipeline from '@salesforce/apex/PartnerPortalDashboard.getSalesPipeline';

const ALL_PROJECTS = 'All Projects';
const PERIODS = ['Weekly', 'Monthly', 'Yearly', 'Custom'];
const CUSTOM = 'Custom';
const REVENUE = 'Revenue';
const UNITS = 'Units';

const LABELS = {
    TITLE: 'Sales Pipeline Status',
    SUBTITLE: 'Sales Performance',
    PROJECT_FILTER: 'Filter By Projects',
    PERIOD_FILTER: 'Filter By',
    REVENUE: 'Sales Revenue',
    UNITS: 'No. of Units',
    EMPTY: 'No sales in this period yet. The chart fills in as your team books units.',
    FROM: 'From Date',
    TO: 'To Date',
    RANGE_ORDER: 'The To Date cannot be before the From Date.',
    LOAD_ERROR: 'The sales pipeline could not be loaded right now. Please try again.',
    CHART_ERROR: 'The chart could not be drawn in this browser.'
};

const NAVY = '#112149';

function errorText(error, fallback) {
    return (error && error.body && error.body.message) || (error && error.message) || fallback;
}

// The Sales Pipeline Status card of the Partner Portal dashboard (PartnerPortalDashboard.getSalesPipeline): the team's
// sales over the last six periods, by value or by units, for one project or all of them. Chart.js is loaded from the
// ChartJs static resource; the figures are scoped exactly as the Sales tile above, so the two can never disagree.
export default class PartnerWebPortalSalesPipeline extends LightningElement {
    chart;
    chartReady = false;
    data;
    loading = true;
    error;

    projectId = '';
    projectName = ALL_PROJECTS;
    period = 'Monthly';
    measure = REVENUE;
    fromDate;
    toDate;

    openMenu;
    labels = LABELS;

    renderedCallback() {
        if (this.chartReady) {
            return;
        }
        this.chartReady = true;
        loadScript(this, CHART_JS)
            .then(() => this.load())
            .catch(() => {
                this.error = LABELS.CHART_ERROR;
                this.loading = false;
            });
    }

    disconnectedCallback() {
        this.destroyChart();
    }

    async load() {
        this.loading = !this.data;
        try {
            this.data = await getSalesPipeline({
                projectId: this.projectId || null,
                period: this.period,
                measure: this.measure,
                fromDate: this.fromDate || null,
                toDate: this.toDate || null
            });
            this.error = undefined;
        } catch (e) {
            this.error = errorText(e, LABELS.LOAD_ERROR);
        } finally {
            this.loading = false;
        }
        this.draw();
    }

    // ---------- the chart ----------
    draw() {
        const canvas = this.template.querySelector('canvas.chart-canvas');
        if (!canvas || !this.data || typeof window.Chart === 'undefined') {
            return;
        }
        this.destroyChart();
        const money = this.measure === REVENUE;
        const currency = this.data.currencyCode || 'LKR';
        const format = value =>
            money ? `${currency} ${Number(value).toLocaleString()}` : String(Number(value));

        this.chart = new window.Chart(canvas.getContext('2d'), {
            type: 'line',
            data: {
                labels: (this.data.points || []).map(p => p.label),
                datasets: [
                    {
                        data: (this.data.points || []).map(p => Number(p.value) || 0),
                        borderColor: NAVY,
                        backgroundColor: NAVY,
                        pointBackgroundColor: NAVY,
                        pointRadius: 5,
                        pointHoverRadius: 7,
                        borderWidth: 2.5,
                        tension: 0.4,
                        fill: false
                    }
                ]
            },
            options: {
                responsive: true,
                maintainAspectRatio: false,
                plugins: {
                    legend: { display: false },
                    tooltip: {
                        displayColors: false,
                        callbacks: { label: ctx => format(ctx.parsed.y) }
                    }
                },
                scales: {
                    x: { grid: { display: false }, ticks: { color: '#6b6b73' } },
                    y: {
                        beginAtZero: true,
                        border: { display: false },
                        grid: { color: '#e8e8ec', borderDash: [4, 4] },
                        ticks: { color: '#6b6b73', callback: value => format(value) }
                    }
                }
            }
        });
    }

    destroyChart() {
        if (this.chart) {
            this.chart.destroy();
            this.chart = undefined;
        }
    }

    // ---------- the filters ----------
    get projectOptions() {
        const all = [{ id: '', name: ALL_PROJECTS }];
        return all.concat((this.data && this.data.projects) || []).map(option => ({
            ...option,
            key: option.id || 'all',
            className: option.id === this.projectId ? 'menu-item menu-item_on' : 'menu-item'
        }));
    }

    get periodOptions() {
        return PERIODS.map(name => ({
            name,
            className: name === this.period ? 'menu-item menu-item_on' : 'menu-item'
        }));
    }

    get projectMenuOpen() {
        return this.openMenu === 'projects';
    }

    get periodMenuOpen() {
        return this.openMenu === 'period';
    }

    get revenueClass() {
        return this.measure === REVENUE ? 'toggle-option toggle-option_on' : 'toggle-option';
    }

    get unitsClass() {
        return this.measure === UNITS ? 'toggle-option toggle-option_on' : 'toggle-option';
    }

    get showEmpty() {
        return !this.loading && !this.error && this.data && !this.data.hasData;
    }

    handleToggleProjects() {
        this.openMenu = this.projectMenuOpen ? undefined : 'projects';
    }

    handleTogglePeriod() {
        this.openMenu = this.periodMenuOpen ? undefined : 'period';
    }

    handleCloseMenus() {
        this.openMenu = undefined;
    }

    handlePickProject(event) {
        this.projectId = event.currentTarget.dataset.id || '';
        this.projectName = event.currentTarget.dataset.name || ALL_PROJECTS;
        this.openMenu = undefined;
        this.load();
    }

    handlePickPeriod(event) {
        this.period = event.currentTarget.dataset.name;
        if (this.isCustom) {
            // The menu stays open for the two dates; nothing is drawn until both are chosen
            return;
        }
        this.fromDate = undefined;
        this.toDate = undefined;
        this.openMenu = undefined;
        this.load();
    }

    get isCustom() {
        return this.period === CUSTOM;
    }

    handleFromDate(event) {
        this.fromDate = event.target.value;
        this.loadCustom();
    }

    handleToDate(event) {
        this.toDate = event.target.value;
        this.loadCustom();
    }

    // A custom range draws only once both ends are in, and only the right way round
    loadCustom() {
        if (!this.fromDate || !this.toDate) {
            return;
        }
        if (this.toDate < this.fromDate) {
            this.error = LABELS.RANGE_ORDER;
            return;
        }
        this.error = undefined;
        this.openMenu = undefined;
        this.load();
    }

    handleRevenue() {
        this.setMeasure(REVENUE);
    }

    handleUnits() {
        this.setMeasure(UNITS);
    }

    setMeasure(measure) {
        if (this.measure === measure) {
            return;
        }
        this.measure = measure;
        this.load();
    }

    handleCloseError() {
        this.error = undefined;
    }
}