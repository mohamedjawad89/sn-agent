import { itsmApi, mlflowTraceUrl } from '@app/config';
import { Chat } from '@app/components/Chat/Chat';
import { when } from '@app/components/ServiceDesk/ServiceDesk';
import { Refusal, refusalOf } from './refusal';
import {
  Alert, AlertActionCloseButton, Button, Card, CardBody, CardTitle, DescriptionList, DescriptionListDescription,
  DescriptionListGroup, DescriptionListTerm, Form, FormGroup, Grid, GridItem, Modal, ModalVariant, PageSection,
  Spinner, Stack, StackItem, Text, TextArea, TextContent, TextVariants,
} from '@patternfly/react-core';
import { Table, Tbody, Td, Th, Thead, Tr } from '@patternfly/react-table';
import axios from 'axios';
import * as React from 'react';
import { Link, useHistory, useLocation } from 'react-router-dom';

/**
 * Bring the page's own refusal chip into view when it appears, so nothing fixed at the bottom covers it. Deferred: the
 * chip appears as the confirm dialog closes, and the page cannot scroll until the dialog has released it.
 */
const showChip = (el: HTMLElement | null) => {
  if (el) setTimeout(() => el.scrollIntoView?.({ block: 'center' }), 150);
};

interface ChangeRow { number: string; short_description: string; type: string; state: string; approval: string; cmdb_ci?: string; start_date?: string; requested_at?: string; }
interface Approval { approver: string; state: string; }
interface Change extends ChangeRow { description?: string; end_date?: string; related_incident?: string | null; approvals?: Approval[]; }
interface Approved { number: string; approval: string; state: string; approvedBy: string; traceId?: string; }

/** The open change from the URL (?open=CHG…), so links from the home and incident screens land on it. */
const useOpen = (): [string | null, (n: string) => void] => {
  const location = useLocation();
  const history = useHistory();
  const open = new URLSearchParams(location.search).get('open');
  return [open, (n: string) => history.replace({ pathname: location.pathname, search: `?open=${n}` })];
};

const ChangeDetail: React.FunctionComponent<{
  number: string; version: number; onApprove: (c: Change) => void; busy: boolean;
  isChangeManager: boolean | null; refused: Refusal | null;
}> =
  ({ number, version, onApprove, busy, isChangeManager, refused }) => {
    const [change, setChange] = React.useState<Change | null>(null);
    const [error, setError] = React.useState<string | null>(null);
    React.useEffect(() => {
      setChange(null);
      setError(null);
      axios.get(itsmApi(`/changes/${encodeURIComponent(number)}`)).then(r => setChange(r.data)).catch(e => setError(refusalOf(e).text));
    }, [number, version]);
    if (error) return <Alert variant="danger" isInline title={`${number} could not be read`}>{error}</Alert>;
    if (!change) return <Spinner size="lg" aria-label="Loading change" />;
    const field = (term: string, value: React.ReactNode) => (
      <DescriptionListGroup>
        <DescriptionListTerm>{term}</DescriptionListTerm>
        <DescriptionListDescription>{value}</DescriptionListDescription>
      </DescriptionListGroup>
    );
    return (
      <Card isRounded aria-label={`Change ${change.number}`}>
        <CardTitle>{change.number}: {change.short_description}</CardTitle>
        <CardBody>
          <Stack hasGutter>
            <StackItem>
              <DescriptionList isHorizontal>
                {field('Type', change.type)}
                {field('State', change.state)}
                {field('Approval', change.approval)}
                {field('Service (CI)', change.cmdb_ci || '—')}
                {field('Planned start', when(change.start_date))}
                {field('Requested', when(change.requested_at))}
                {field('Related incident', change.related_incident
                  ? <Link to={`/incidents/${change.related_incident}`}>{change.related_incident}</Link> : '—')}
                {field('Approvals', change.approvals && change.approvals.length
                  ? <ul aria-label="Approvals">{change.approvals.map((a, i) => <li key={i}>{a.approver}: {a.state}</li>)}</ul>
                  : 'None yet')}
              </DescriptionList>
            </StackItem>
            <StackItem><div className="plain-text">{change.description || ''}</div></StackItem>
            {change.approval === 'requested' && (
              <StackItem>
                <Button variant="primary" onClick={() => onApprove(change)} isDisabled={busy} isLoading={busy}>Approve</Button>
                {isChangeManager !== null && (
                  <Text component={TextVariants.small} className="approve-hint" data-testid="approve-hint" style={{ display: "inline", marginLeft: "var(--pf-v5-global--spacer--md)" }}>
                    {isChangeManager ? 'You can approve this change.' : 'The platform checks your role when you press Approve.'}
                  </Text>
                )}
                {refused && refused.status === 403 && (
                  <div ref={showChip}><span className="error-chip" data-testid="refusal-chip">
                    {refused.tool || 'approve_change'}: {refused.text}
                  </span></div>
                )}
              </StackItem>
            )}
          </Stack>
        </CardBody>
      </Card>
    );
  };

/** Changes awaiting approval; Approve is shown to everyone (the platform decides who may approve). */
const ChangeApprovals: React.FunctionComponent = () => {
  const [rows, setRows] = React.useState<ChangeRow[] | null>(null);
  const [listError, setListError] = React.useState<string | null>(null);
  const [open, setOpen] = useOpen();
  const [confirming, setConfirming] = React.useState<Change | null>(null);
  const [comment, setComment] = React.useState('');
  const [pending, setPending] = React.useState(false);
  const inFlight = React.useRef(false);
  const [approved, setApproved] = React.useState<Approved | null>(null);
  const [failure, setFailure] = React.useState<Refusal | null>(null);
  const [isChangeManager, setIsChangeManager] = React.useState<boolean | null>(null);
  const [version, setVersion] = React.useState(0);

  React.useEffect(() => {
    axios.get(itsmApi('/changes'), { params: { approval: 'requested' } })
      .then(r => {
        setRows(r.data.changes);
        if (!open && r.data.changes.length) setOpen(r.data.changes[0].number);
      })
      .catch(e => setListError(refusalOf(e).text));
    axios.get(itsmApi('/me')).then(r => setIsChangeManager(!!r.data.isChangeManager)).catch(() => setIsChangeManager(null));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const approve = () => {
    if (!confirming || inFlight.current) return;   // one request, however often the button is pressed
    inFlight.current = true;
    setPending(true);
    setFailure(null);
    const number = confirming.number;
    axios.post(itsmApi(`/changes/${encodeURIComponent(number)}/approve`), comment.trim() ? { comment: comment.trim() } : {})
      .then(r => {
        setApproved(r.data);
        setRows(rs => (rs || []).filter(c => c.number !== number));
        setVersion(v => v + 1);
      })
      .catch(e => setFailure(refusalOf(e)))
      .finally(() => {
        inFlight.current = false;
        setPending(false);
        setConfirming(null);
        setComment('');
      });
  };

  return (
    <PageSection>
      <TextContent>
        <Text component={TextVariants.h1}>Change approvals</Text>
        <Text component={TextVariants.p}>Changes requested in the last seven days that wait for approval.</Text>
      </TextContent>
      <Stack hasGutter className="simple-padding">
        {approved && (
          <StackItem>
            <Alert variant="success" isInline title={`${approved.number} approved by ${approved.approvedBy}`}
              actionClose={<AlertActionCloseButton onClose={() => setApproved(null)} />}>
              Approval {approved.approval}, state {approved.state}.{' '}
              {approved.traceId && <a href={mlflowTraceUrl(approved.traceId)} target="_blank" rel="noreferrer">trace {approved.traceId}</a>}
            </Alert>
          </StackItem>
        )}
        {failure && failure.status !== 403 && (
          <StackItem>
            {failure.status === 409 ? (
              <Alert variant="warning" isInline title={failure.text}
                actionClose={<AlertActionCloseButton onClose={() => setFailure(null)} />}>
                The change was not approved{failure.code ? ` (${failure.code})` : ''}.
              </Alert>
            ) : failure.status === 503 ? (
              <Alert variant="danger" isInline title="The assistant has been disabled by an operator."
                actionClose={<AlertActionCloseButton onClose={() => setFailure(null)} />}>
                Nothing was approved.
              </Alert>
            ) : (
              <Alert variant="danger" isInline title="The change was not approved"
                actionClose={<AlertActionCloseButton onClose={() => setFailure(null)} />}>{failure.text}</Alert>
            )}
          </StackItem>
        )}
        <StackItem>
          <Grid hasGutter>
            <GridItem span={12}>
              <Stack hasGutter>
                <StackItem>
                  <Card isRounded>
                    <CardTitle>Awaiting approval</CardTitle>
                    <CardBody>
                      {listError && <Alert variant="danger" isInline title="Changes could not be read">{listError}</Alert>}
                      {!listError && !rows && <Spinner size="md" aria-label="Loading changes" />}
                      {rows && rows.length === 0 && <Text>No changes wait for approval.</Text>}
                      {rows && rows.length > 0 && (
                        <Table aria-label="Changes awaiting approval" variant="compact">
                          <Thead><Tr><Th>Number</Th><Th>Short description</Th><Th>Type</Th><Th>Service</Th><Th>Requested</Th></Tr></Thead>
                          <Tbody>
                            {rows.map(c => (
                              <Tr key={c.number} isClickable isRowSelected={c.number === open} onRowClick={() => setOpen(c.number)}>
                                <Td dataLabel="Number" modifier="nowrap">{c.number}</Td>
                                <Td dataLabel="Short description">{c.short_description}</Td>
                                <Td dataLabel="Type">{c.type}</Td>
                                <Td dataLabel="Service">{c.cmdb_ci || '—'}</Td>
                                <Td dataLabel="Requested">{when(c.requested_at)}</Td>
                              </Tr>
                            ))}
                          </Tbody>
                        </Table>
                      )}
                    </CardBody>
                  </Card>
                </StackItem>
                {open && (
                  <StackItem>
                    <ChangeDetail number={open} version={version} busy={pending} onApprove={c => { setFailure(null); setConfirming(c); }}
                      isChangeManager={isChangeManager} refused={failure && failure.status === 403 ? failure : null} />
                  </StackItem>
                )}
              </Stack>
            </GridItem>
          </Grid>
          <Chat recordNumber={open || undefined} />
        </StackItem>
      </Stack>
      <Modal variant={ModalVariant.small} title={confirming ? `Approve ${confirming.number}?` : 'Approve'}
        isOpen={!!confirming} onClose={() => !pending && setConfirming(null)}
        actions={[
          <Button key="confirm" variant="primary" onClick={approve} isDisabled={pending} isLoading={pending}>Approve</Button>,
          <Button key="cancel" variant="link" onClick={() => setConfirming(null)} isDisabled={pending}>Cancel</Button>,
        ]}>
        <Form onSubmit={e => e.preventDefault()}>
          <Text>{confirming?.short_description}</Text>
          <FormGroup label="Comment (optional)" fieldId="approve-comment">
            <TextArea id="approve-comment" value={comment} onChange={(_e, v) => setComment(v)} maxLength={500}
              aria-label="Approval comment" />
          </FormGroup>
        </Form>
      </Modal>
    </PageSection>
  );
};

export { ChangeApprovals };
