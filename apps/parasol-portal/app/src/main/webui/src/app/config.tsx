// Portal settings. Each one can be overridden at build time through the environment (dotenv-webpack).
//
// The turn's trace in MLflow: the portal (portal.apps.<domain>) and the OpenShift AI dashboard
// (rh-ai.apps.<domain>, MLflow under /mlflow) share the cluster domain; chat traces land in workspace
// parasol-secured, experiment 1. MLflow trace ids are "tr-" + the OTel trace id. In the template,
// {host} is the dashboard host, {traceId} the OTel trace id and {workspace} the MLflow workspace.
const config = {
    backend_api_url: process.env.BACKEND_API_URL || window.location.protocol + '//' + window.location.host + '/api',
    mlflow_trace_url_template: process.env.MLFLOW_TRACE_URL_TEMPLATE ||
        'https://{host}/mlflow/#/experiments/1/traces?selectedEvaluationId=tr-{traceId}&workspace={workspace}',
    mlflow_workspace: process.env.MLFLOW_WORKSPACE || 'parasol-secured',
};

/** The MLflow link of one turn's trace (the same URL the chat panel builds today). */
export const mlflowTraceUrl = (traceId: string): string =>
    config.mlflow_trace_url_template
        .replace('{host}', window.location.host.replace(/^[^.]+\./, 'rh-ai.'))
        .replace('{traceId}', encodeURIComponent(traceId))
        .replace('{workspace}', encodeURIComponent(config.mlflow_workspace));

/** The desk API (all screens read through the same tools as the assistant). */
export const itsmApi = (path: string): string => config.backend_api_url + '/itsm' + path;

export default config;
