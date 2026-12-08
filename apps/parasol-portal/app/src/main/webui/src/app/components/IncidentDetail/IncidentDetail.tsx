import { itsmApi } from '@app/config';
import { Chat } from '@app/components/Chat/Chat';
import { when } from '@app/components/ServiceDesk/ServiceDesk';
import { Refusal, refusalOf } from '@app/components/ChangeApprovals/refusal';
import {
  Alert,
  Breadcrumb,
  BreadcrumbItem,
  Card,
  CardBody,
  CardTitle,
  DescriptionList,
  DescriptionListDescription,
  DescriptionListGroup,
  DescriptionListTerm,
  Grid,
  GridItem,
  PageSection,
  Spinner,
  Stack,
  StackItem,
  Text,
  TextContent,
  TextVariants,
} from '@patternfly/react-core';
import axios from 'axios';
import * as React from 'react';
import { Link, useParams } from 'react-router-dom';

interface WorkNote {
  at: string;
  text: string;
}
interface Incident {
  number: string;
  short_description: string;
  description?: string;
  priority: number;
  state: string;
  cmdb_ci?: string;
  opened_at?: string;
  work_notes_tail?: WorkNote[];
  related_change?: string | null;
}

/** One incident: its fields, the description as plain text, the last work notes, and the assistant with it as context. */
const IncidentDetail: React.FunctionComponent = () => {
  const { number } = useParams<{ number: string }>();
  const [incident, setIncident] = React.useState<Incident | null>(null);
  const [error, setError] = React.useState<Refusal | null>(null);

  React.useEffect(() => {
    setIncident(null);
    setError(null);
    axios
      .get(itsmApi(`/incidents/${encodeURIComponent(number)}`))
      .then((r) => setIncident(r.data))
      .catch((e) => setError(refusalOf(e)));
  }, [number]);

  const field = (term: string, value: React.ReactNode) => (
    <DescriptionListGroup>
      <DescriptionListTerm>{term}</DescriptionListTerm>
      <DescriptionListDescription>{value}</DescriptionListDescription>
    </DescriptionListGroup>
  );

  return (
    <PageSection>
      <Breadcrumb>
        <BreadcrumbItem render={() => <Link to="/">Service desk</Link>} />
        <BreadcrumbItem isActive>{number}</BreadcrumbItem>
      </Breadcrumb>
      <TextContent>
        <Text component={TextVariants.h1}>
          {incident ? `${incident.number}: ${incident.short_description}` : number}
        </Text>
      </TextContent>
      {error && error.status === 403 && (
        /* A gateway refusal (R2/R3: e.g. the guardrails blocked this ticket's content): the red chip, and the
           assistant stays available with the number. */
        <Grid hasGutter className="simple-padding">
          <GridItem lg={7} md={12}>
            <span className="error-chip" data-testid="refusal-chip">
              {error.tool || 'get_incident'}: {error.text}{/MCP gateway/.test(error.text) ? '' : ' (MCP gateway)'}
            </span>
          </GridItem>
          <GridItem lg={5} md={12}>
            <Chat recordNumber={number} />
          </GridItem>
        </Grid>
      )}
      {error && error.status !== 403 && (
        <Alert variant="danger" isInline title={`${number} could not be read`}>
          {error.text}
        </Alert>
      )}
      {!error && !incident && <Spinner size="lg" aria-label="Loading incident" />}
      {incident && (
        <Grid hasGutter className="simple-padding">
          <GridItem lg={7} md={12}>
            <Stack hasGutter>
              <StackItem>
                <Card isRounded>
                  <CardTitle>Details</CardTitle>
                  <CardBody>
                    <DescriptionList isHorizontal>
                      {field('Priority', `P${incident.priority}`)}
                      {field('State', incident.state.replace('_', ' '))}
                      {field('Service (CI)', incident.cmdb_ci || '—')}
                      {field('Opened', when(incident.opened_at))}
                      {field(
                        'Related change',
                        incident.related_change ? (
                          <Link to={`/changes?open=${incident.related_change}`}>{incident.related_change}</Link>
                        ) : (
                          '—'
                        ),
                      )}
                    </DescriptionList>
                  </CardBody>
                </Card>
              </StackItem>
              <StackItem>
                <Card isRounded>
                  <CardTitle>Description</CardTitle>
                  {/* Plain text: React escapes it, and pre-wrap keeps the reporter's line breaks. */}
                  <CardBody>
                    <div className="plain-text" data-testid="incident-description">
                      {incident.description || '—'}
                    </div>
                  </CardBody>
                </Card>
              </StackItem>
              <StackItem>
                <Card isRounded>
                  <CardTitle>Last work notes</CardTitle>
                  <CardBody>
                    {incident.work_notes_tail && incident.work_notes_tail.length ? (
                      <ul className="work-notes" aria-label="Work notes">
                        {incident.work_notes_tail.map((n, i) => (
                          <li key={i}>
                            <Text component={TextVariants.small}>{when(n.at)}</Text>
                            <div className="plain-text">{n.text}</div>
                          </li>
                        ))}
                      </ul>
                    ) : (
                      'No work notes yet.'
                    )}
                  </CardBody>
                </Card>
              </StackItem>
            </Stack>
          </GridItem>
          <GridItem lg={5} md={12}>
            <Chat recordNumber={incident.number} />
          </GridItem>
        </Grid>
      )}
    </PageSection>
  );
};

export { IncidentDetail };
