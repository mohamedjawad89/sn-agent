import { EmptyState, EmptyStateBody, EmptyStateHeader, EmptyStateIcon, PageSection } from '@patternfly/react-core';
import { CubesIcon } from '@patternfly/react-icons';
import * as React from 'react';

/** Stands in for a desk screen until its package lands (WP6, WP7). */
const Placeholder: React.FunctionComponent<{ title: string }> = ({ title }) => (
    <PageSection>
        <EmptyState>
            <EmptyStateHeader titleText={title} headingLevel="h1" icon={<EmptyStateIcon icon={CubesIcon} />} />
            <EmptyStateBody>This screen is being built.</EmptyStateBody>
        </EmptyState>
    </PageSection>
);

/** A route component that shows a placeholder with a fixed title. */
const placeholder = (title: string): React.FunctionComponent => {
    const Screen: React.FunctionComponent = () => <Placeholder title={title} />;
    Screen.displayName = `Placeholder(${title})`;
    return Screen;
};

export { Placeholder, placeholder };
