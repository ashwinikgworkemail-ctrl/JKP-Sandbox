({
    init: function (component) {
        var ref = component.get('v.pageReference');
        var state = ref && ref.state;
        if (state && state.c__recordId) {
            component.set('v.recordId', state.c__recordId); // Opportunity Id or Task Id
        }
    }
})