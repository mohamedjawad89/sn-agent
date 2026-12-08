// How the desk API's refusals look to a screen (Portal API outcomes, WP10): 403 gateway refusal {error, tool};
// 409 typed tool error {code, message}; 503 agent disabled {error}; anything else {error}.
export interface Refusal { status: number; text: string; code?: string; tool?: string; }

export const refusalOf = (e: unknown): Refusal => {
  const ax = e as { response?: { status?: number; data?: { error?: string; message?: string; code?: string; tool?: string } }; message?: string };
  const d = ax?.response?.data || {};
  return {
    status: ax?.response?.status || 0,
    text: d.error || d.message || ax?.message || 'The request failed.',
    code: d.code,
    tool: d.tool,
  };
};
