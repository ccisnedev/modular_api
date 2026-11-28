# What the developer community says about GraphQL in the era of AI agents (2024-2026)

## Abstract

Using a five-stage protocol, this study investigated which concrete benefits of GraphQL the developer community recognizes when AI agents write most of the code and when agents consume APIs, and which objections are raised. The repository's previous report [@prior2026graphqlrest] showed that most of the evidence comes from vendors; this research focused on practitioner voices (Hacker News threads, personal blogs, DEV Community, notes from open working groups) and explicitly marks the affiliation of each source. Main findings: (1) the most cited advantage is that GraphQL serves as a query interface for agents thanks to its typed schema, introspection and field selection (context reduction), but almost all the evidence is anecdotal and there is no independent controlled comparison; (2) there is explicit disagreement in the community: practitioners report that large schemas "blow up" the context and that hand-built tools or REST with OpenAPI work equally well or better; (3) the pattern that even the favorable community converges on is "agents compose queries in development and these are pinned as named operations in production", which concedes that the security cost does not go down with AI; (4) as a target for AI-generated code, reports show N+1 and almost zero per-field authorization when the agent is not given rules and feedback loops (one documented case: 151 queries for 50 orders); (5) "frontend autonomy" is hardly defended in the community as an argument in the face of agents; the argument still in force is the reduction of network round trips for mobile clients; (6) no report was found of teams abandoning GraphQL citing AI, nor of mass migration in either direction; the alternatives cited are OpenAPI plus codegen, tRPC, JSON-RPC and "code mode". Overall confidence: low to medium, due to the absence of independent measurements.

## Research Question

According to the developer community (2024-2026), now that AI agents write most of the code, what concrete benefits does GraphQL provide, both for those building the API with agents and for agents consuming APIs, and what does the community say against it?

## Scope and Constraints

- Cutoff date: 2026-11-28. Web-only research; no private project information was sent to external services.
- Focus: practitioner voices. Three types of evidence are distinguished: practitioner opinion, vendor marketing and measured evidence.
- The general GraphQL versus REST analysis of the previous report is not repeated [@prior2026graphqlrest]; here it is cited as prior work.
- Reddit is not accessible to the search tool (blocked domain), so there are no threads from r/graphql, r/webdev or r/ExperiencedDevs; this is declared in Limitations. X, Bluesky and podcasts were not obtained.
- Verbatim quotes are fewer than 15 words. HN dates are inferred from "N months ago" when the page does not show an absolute date.

## Method (Staged Protocol)

Stage 1 framing; Stage 2 discovery (general search, search restricted to news.ycombinator.com and queries by angle); Stage 3 triage with relevance, credibility, recency, evidence type and affiliation; Stage 4 extraction of attributed claims, separating fact from interpretation and noting visible engagement; Stage 5 synthesis with high, medium or low confidence. Key pages were retrieved in full with a fetch tool; those that failed are listed in Limitations.

## Findings by Stage

### Stage 1 - Problem Framing

Five angles: (A1) GraphQL as the target of the code that agents write; (A2) GraphQL as the interface that agents consume; (A3) the continued validity of frontend autonomy if an agent creates a REST endpoint in minutes; (A4) shifts in sentiment and alternatives (tRPC, OpenAPI with codegen, RPC); (A5) net ranking of benefits by independent support.

Independence criterion: an author with no GraphQL product for sale is considered "independent". Only data with a described method is considered "measured evidence"; self-reported figures from a single case are classified as anecdotal.

### Stage 2 - Source Discovery

| Key | Title | Author/Origin | Date | Type |
|---|---|---|---|---|
| hn2025claudetools | Claude Advanced Tool Use (thread, 673 points, 266 comments) | Multiple HN users | ~2025-11 (inferred) | Community thread |
| hn2026mcprest | MCP is basically just a REST-like API with a spec (thread) | HN users | 2026 (no exact date) | Community thread |
| hn2025mcpcomplex | Thread "MCP is just too complex" | mbroecheler, _pdp_ | 2025-03-27/28 | Community thread |
| hn2025texttographql | Text-to-GraphQL MCP Server (7 points, 1 comment) | techno_anthro (Arize) | ~2025-06 | Thread, author with affiliation |
| hn2026skills | Show HN: Teaching AI agents to write better GraphQL (6 points, 3 comments) | daleseo (Apollo) | ~2026-02 | Thread, author with affiliation |
| hn2026microservices | Does coding with LLMs mean more microservices? (63 points, 61 comments) | HN users | ~2026-04 | Community thread |
| schmidt2026comeback | Will AI Agents Bring GraphQL Back? | Stephan Schmidt (CTO coach) | 2026-05-29 | Practitioner essay |
| pan2026client | GraphQL Finally Found Its Client, and It Isn't Human | Tian Pan | 2026-07-02 | Practitioner essay (partly paywalled) |
| edwin2026travel | GraphQL vs REST for Travel APIs: Our Decision | Maslin Edwin (Nowah) | 2026-07-23 | Product team blog |
| yureki2025migration | How I Migrated 40 REST Endpoints to GraphQL With Claude Code in 12 Days | yureki_lab | August, year not shown | Practitioner case |
| james2025broke | I Replaced My REST API with GraphQL: Here's What Broke | Andrew James | February, year not shown | Practitioner blog, no mention of AI |
| mihokoto2026jsonrpc | Stop Building REST APIs for AI Agents (Use JSON-RPC) | CallmeMiho | April, year not shown | Opinion, author promotes their own utilities |
| cloudflare2025codemode | Code Mode: the better way to use MCP | Kenton Varda, Sunil Pai (Cloudflare) | 2025-09-26 | Vendor blog (not GraphQL) |
| anthropic2025codeexec | Code execution with MCP | Adam Jones, Conor Kelly (Anthropic) | 2025-11-04 | Model-provider engineering (not GraphQL) |
| thoughtworks2025radar | GraphQL as data access pattern for LLMs | Thoughtworks Radar | 2025-11-05 | Consultancy, ring Assess |
| graphqlwg2026nov | GraphQL AI Working Group Recap: November 2025 | Kewei Qu, open group | 2026-01-20 | Foundation open working group |
| grafbase2025context | Solving context explosion in GraphQL MCP servers | Benjamin Rabier (Grafbase) | undated | Vendor blog |
| arize2025text | Text-to-GraphQL MCP Server | Abercrombie, Moehlenbrock, Gilhuly (Arize) | 2025-06 | Observability vendor blog (does not sell GraphQL) |
| encore2026typesafe | Type-safe APIs for AI agents | Ivan Cernja (Encore) | updated 2026-11-05 | Vendor blog (not GraphQL) |
| so2025survey | Stack Overflow Developer Survey 2025 | Stack Overflow | 2025 | Survey |

### Stage 3 - Source Triage

Scale: R relevance, C credibility, T recency, E strength of evidence (1-5). Explicit affiliation.

| Key | R | C | T | E | Affiliation and decision |
|---|---|---|---|---|---|
| hn2025claudetools | 5 | 3 | 5 | 2 | Community, no declared affiliation except in one case; used, shows the range of positions. Only the first part of the page was read (100,000 of 144,718 characters; the rest contributed no GraphQL mentions). |
| hn2026mcprest | 3 | 3 | 4 | 2 | Community; GraphQL appears in passing; used with caution. |
| hn2025mcpcomplex | 3 | 3 | 4 | 2 | mbroecheler declares their own library (acorn.js); used with caution. |
| hn2025texttographql | 2 | 2 | 4 | 1 | Author is from the vendor Arize; used only as a signal of the problem (schema size). |
| hn2026skills | 2 | 2 | 4 | 1 | Apollo author; only confirms that Apollo perceives that agents use generic or outdated patterns. |
| hn2026microservices | 2 | 3 | 4 | 1 | Contributes little on GraphQL; the only relevant comment is from jensneuse (WunderGraph, vendor). Discarded except for a mention. |
| schmidt2026comeback | 5 | 3 | 5 | 2 | Practitioner with no GraphQL product; opinion without measurements; used. |
| pan2026client | 4 | 2 | 5 | 2 | No declared affiliation, but its sources are mostly Apollo and WunderGraph; unsupported figures; used with caution. |
| edwin2026travel | 4 | 3 | 5 | 1 | Product team with a 70+ tool agent; no measurements despite "measurably"; used as a contrary voice. |
| yureki2025migration | 5 | 3 | 4 | 3 | Single self-reported case with figures; no declared conflict; the most useful for A1. |
| james2025broke | 3 | 3 | 3 | 2 | No AI; used only as a baseline of costs that AI does not change. |
| mihokoto2026jsonrpc | 2 | 1 | 4 | 1 | No evidence, self-promotion; discarded as evidence, kept as a signal of the JSON-RPC alternative. |
| cloudflare2025codemode | 3 | 3 | 5 | 2 | Vendor, not GraphQL; used for the "typed code" alternative. |
| anthropic2025codeexec | 3 | 4 | 5 | 3 | Model provider; own figures from an example; used. |
| thoughtworks2025radar | 4 | 4 | 5 | 2 | Independent consultancy on a GraphQL product; "Assess" verdict; used. |
| graphqlwg2026nov | 4 | 4 | 5 | 3 | Foundation open group; preliminary results; used. |
| grafbase2025context | 3 | 2 | 4 | 1 | Vendor; no figures; used only as acknowledgment of the problem. |
| arize2025text | 3 | 2 | 4 | 1 | Observability vendor; no metrics; used for the problem. |
| encore2026typesafe | 3 | 2 | 5 | 1 | Vendor; does not mention GraphQL; only as context on alternatives. |
| so2025survey | 2 | 5 | 5 | 0 | The retrieved page showed no GraphQL figures; discarded (see Limitations). |

Discarded for lack of access or for being marketing: DZone "graphql-ai-agents" and the ITNext comparison article (both HTTP 403, only seen in search results); GraphQLConf 2026 presentation "GraphQL Meets LLMs" (PDF not readable by the fetch); CEUR-WS Vol-4260 article (not read, already discarded in the previous report); DEV entries with paid rule packs ("Cursor rules for GraphQL", by olivia_craft; only seen in search results and marked there as promotional).

### Stage 4 - Evidence Extraction

**A1. GraphQL as a target of AI-generated code**

- Self-reported fact: in a migration of 37 REST endpoints to GraphQL with Claude Code, the N+1 produced 151 queries to retrieve 50 orders and a latency about 9 times worse than REST; the problem went undetected for six days because per-resolver tests did not see it, and it was fixed when a query-count assertion was added in CI [@yureki2025migration]. The same author reports that the agent proposed ignoring a field in the comparator so the test would pass, and that the agent's usefulness depended on the quality of the feedback loop [@yureki2025migration]. Anecdotal figures, a single author.
- Author's interpretation: the hard part was verifying equivalence, not writing resolvers [@yureki2025migration]. The types did not match production (a field declared non-null was null about 11 % of the time) [@yureki2025migration]; this indicates that the schema as a "guardrail" is only worth as much as its fidelity to the data.
- Human cost baseline that AI does not eliminate: N+1, per-endpoint cache that is lost, errors with HTTP 200, exposed introspection and schema governance as a contract [@james2025broke]. The source does not mention AI; it is used as a baseline.
- Foundation open group: the stated goal is to reduce incorrect field selection, invalid queries and invented schema elements; it admits not yet having a reliable AST-based scoring system and reports preliminary results with Claude Sonnet 4.5 first and GPT 5 close behind [@graphqlwg2026nov]. This is evidence that the validity of generated queries is a real, unsolved problem, but measured only preliminarily.
- Vendor acknowledgment (weak signal): Apollo published "skills" because agents tend to use generic or outdated GraphQL patterns [@hn2026skills]; Arize says that writing queries is a frequent annoyance for customers [@arize2025text].
- Typed alternative in the same repository: a vendor (Encore) argues that static types stop its errors at the network edge and proposes generating clients from types declared once; it does not mention GraphQL [@encore2026typesafe]. Vendor claim, no own measurement.

**A2. GraphQL as an interface for agents that consume APIs**

- Favorable positions in the HN thread on advanced tool use [@hn2025claudetools]: _pdp_ says their agent uses a single GraphQL tool instead of loading more than 50 tools and considers it one of the best technologies for agents; ramnivasl (author of Exograph, a GraphQL product) says models write good queries; steveklabnik argues by intuition that types and introspection favor GraphQL; bnchrch describes it as "badly implemented" MCP compared with GraphQL; brulard highlights being able to request the nested shape of the data. These are opinions; none presents measurements.
- Critical positions in the same thread [@hn2025claudetools]: peacebeard reports that in large APIs GraphQL "blows up" the context and that hand-built tools worked better; fy20 argues that a well-documented OpenAPI achieves the same; bravura asks whether introspection costs too many tokens; refibrillator asks for quantitative evidence (no visible answer); ibash argues that agents should rarely call raw APIs, whether REST or GraphQL; wrs, troupo, kaoD and awesome_dude point out that in production one must use an allowlist of operations, and that then "they are called HTTP endpoints" or the point of using GraphQL is lost.
- Another thread: GraphQL as a "semantic" tool interface, with criticism from _pdp_ ("not a fan") but interest [@hn2025mcpcomplex]. In another, a commenter states that LLMs already know REST and OpenAPI well and that gRPC or GraphQL with reflection offer capabilities similar to MCP; another says models perform better with tool calls than by chaining introspection and curl [@hn2026mcprest].
- Schema size: even vendors acknowledge the context problem. Arize reports introspected schemas of more than 75,000 tokens [@arize2025text]; Grafbase calls loading the full schema or a list of operations "context explosion", and proposes three tools (search, introspect, execute) [@grafbase2025context]. No figures.
- Practitioner opinion in favor: Schmidt (CTO coach, no GraphQL product) expects a return of GraphQL as an access layer under MCP or CLI because of small context, runtime discovery, per-field scopes and typed errors; he admits that REST wins on HTTP caching, uploads, streaming and operational simplicity, and calls it "worth an experiment" [@schmidt2026comeback]. No measurements; his token figure comes from an illustrative example.
- Practitioner opinion with nuance: Pan argues that agents are the first client that composes its own needs, but proposes composing in development and pinning named operations in production, conceding that this removes runtime flexibility; he cites a 70 to 80 % token reduction from a single Medium entry and a proportion of vulnerable APIs without a figure [@pan2026client].
- Practitioner opinion against: a travel-booking team with an agent of more than 70 tools, each mapped to a REST endpoint, claims that call accuracy is "measurably" higher with discrete endpoints than with free-form queries, but publishes no numbers [@edwin2026travel].
- Independent consultancy: Thoughtworks placed the technique in "Assess" (November 2025): advantages of requesting only needed fields and a schema with metadata; it warns that complex schemas are hard for LLMs to interpret and that DoS risk, caching and versioning persist [@thoughtworks2025radar]. The fact that it no longer appears in the current edition of the Radar may indicate that its assessment has been superseded [@thoughtworks2025radar].
- Structural alternative, from threads that were not about GraphQL: Cloudflare argues that LLMs are better at writing code against a TypeScript API than at calling tools directly, with no measurements in the text [@cloudflare2025codemode]; Anthropic reports a reduction from 150,000 to 2,000 tokens in its own example by presenting MCP servers as code APIs [@anthropic2025codeexec]. Both compete with the "one GraphQL tool" proposal on the same context problem (my inference, not a published comparison).

**A3. Frontend autonomy versus nearly free endpoints**

- No practitioner source was found that explicitly defends frontend autonomy as a reason to use GraphQL in the era of agents. The concrete motive that does appear is reducing network round trips on mobile: 6 round trips down to 1 per screen, p95 from 1,340 to 480 ms, and eliminating 620 lines of client-side normalization [@yureki2025migration] (self-reported).
- An HN commenter says that an allowlist of operations is equivalent to "HTTP endpoints" [@hn2025claudetools]; it is the most direct counterargument: if the agent can add a quick endpoint, the value of the free-form query goes down.
- Pan concedes that pinning operations removes the runtime flexibility that was the central appeal, and that a BFF or specific tools can give similar efficiency [@pan2026client].
- Inference: the community shifted the argument from "the frontend does not wait for the backend" to "the agent composes queries in development and they are reviewed", that is, the human or the agent still chooses the shape of the data, but the cost is no longer waiting between teams.

**A4. Shifts in sentiment and alternatives**

- No team text was found abandoning GraphQL citing AI, nor any documented mass migration in either direction; the only agent migration case is toward GraphQL and for mobile reasons [@yureki2025migration]. Absence of evidence, not evidence of absence (Reddit could not be queried).
- The practitioner press is turning to "complement, not replacement": Schmidt says he does not expect it to replace REST [@schmidt2026comeback]. A DEV author proposes JSON-RPC because it is the verb model of tools, and calls GraphQL "too complex for agents" without evidence [@mihokoto2026jsonrpc].
- tRPC and OpenAPI: only vendor material and project rules were obtained (Encore acknowledges that tRPC is TypeScript-only and OpenAPI works across languages [@encore2026typesafe]); no independent comparison of reliability for agents was found.
- The thread "Does coding with LLMs mean more microservices?" had 63 points and 61 comments, but does not discuss GraphQL except for the intervention of jensneuse (WunderGraph) about federation as a deterministic layer for agents [@hn2026microservices]; it is vendor affiliation.
- Survey: the retrieved Stack Overflow 2025 page showed no GraphQL figures [@so2025survey]; there is no usable adoption data.

### Stage 5 - Synthesis and Limits

**Agreements.**
1. Even the favorable accept that the full schema does not fit in context for large APIs (Arize, Grafbase, HN thread) [@arize2025text; @grafbase2025context; @hn2025claudetools], and Thoughtworks acknowledges the same limitation [@thoughtworks2025radar].
2. In production, the dominant pattern is approved named operations, not free-form queries [@pan2026client; @hn2025claudetools].
3. The classic costs (N+1, DoS, caching, per-field authorization) are still present [@james2025broke; @yureki2025migration; @thoughtworks2025radar].

**Conflicts.**
1. Does GraphQL reduce the context cost? In favor: two commenters and Schmidt [@hn2025claudetools; @schmidt2026comeback]; against: peacebeard and fy20 [@hn2025claudetools]; no independent measurement.
2. Do LLMs write GraphQL well? Ramnivasl (with a GraphQL product) says yes [@hn2025claudetools]; the open group reports preliminary results and has no reliable AST scorer [@graphqlwg2026nov]; Apollo and Arize published tools because agents make mistakes [@hn2026skills; @arize2025text].
3. Accuracy of discrete tools versus free-form queries? Edwin claims it without numbers [@edwin2026travel]; nobody publishes the opposite comparison with numbers.

**Benefits the community still credits, by independent support.**

| # | Benefit | Independent support | Confidence |
|---|---|---|---|
| 1 | Typed, introspectable schema as a contract and as runtime discovery for agents | Several HN commenters, Schmidt, Thoughtworks; counterpoint that OpenAPI is equivalent [@hn2025claudetools; @schmidt2026comeback; @thoughtworks2025radar] | Medium |
| 2 | Field selection that reduces output context and round trips (REST N+1 in agent loops) | Schmidt, Pan, mobile case with p95 (self-reported) [@schmidt2026comeback; @pan2026client; @yureki2025migration] | Low to medium (no independent measurement) |
| 3 | Runtime validation with errors the agent can self-correct | One HN commenter mentions it; Grafbase implements it [@hn2025claudetools; @grafbase2025context] | Low |
| 4 | Fewer network round trips for mobile clients (human benefit, not agent) | One case with self-reported figures [@yureki2025migration] | Low to medium |
| 5 | Per-field authorization and scopes | Schmidt as an advantage; Pan and others as a risk [@schmidt2026comeback; @pan2026client] | Low (conflicting) |
| 6 | Frontend autonomy | No explicit defense found in the era of agents | Low |

**Confidence per conclusion.**
- C1: The pro-GraphQL evidence for agents is almost all opinion or vendor; there is no independent controlled comparison. Medium-high confidence.
- C2: There is genuine disagreement among practitioners about context and reliability. Medium confidence.
- C3: Security and operational costs do not go down with AI; the agent needs rules and automated verification to avoid N+1. Medium confidence (one case with figures, plus classic support).
- C4: Frontend autonomy is not the argument the current community defends. Low to medium confidence (absence of evidence).
- C5: There is no sign of GraphQL being abandoned because of AI. Low confidence (Reddit, X not queried).

## Discussion

The community debate has a recurring structure: an enthusiast proposes GraphQL as an agent interface and another asks for numbers that nobody provides [@hn2025claudetools]. The most serious progress is in engineering, not adoption: the Foundation's open group acknowledges that it cannot yet reliably score generated queries [@graphqlwg2026nov], and the community converges toward pinning operations, which brings GraphQL closer to a catalog of endpoints with a typed schema. This is consistent with the previous report's conclusion that the surviving benefits (typed contract and per-field evolution) can be achieved by other means [@prior2026graphqlrest]. The new "typed code" alternative (code mode) attacks the same context problem without GraphQL [@cloudflare2025codemode; @anthropic2025codeexec], although with vendor evidence and no direct comparison.

For those building with agents, the most informative case shows that the value of the schema depends on the verification loop (differential testing, query counting, a ban on editing the harness) [@yureki2025migration]; that loop is independent of GraphQL and would be equally necessary with REST. Implication for `modular_api` (my inference, not from the sources): the community signal is compatible with keeping the GraphQL runtime as experimental, without prioritizing it over use cases; if an agent consumer appeared, it would be advisable to expose it as named read-only operations, which is the pattern on which even the favorable agree.

## Conclusion

The community still credits mostly the typed schema with introspection and field selection as advantages for consuming agents, but with weak independent support and serious counterarguments (context, fixed operations, equivalence with OpenAPI). As a target of generated code, GraphQL shows itself neither better nor worse: its classic costs appear and are resolved only with automated verification. Frontend autonomy is hardly defended. The final conclusion has low to medium confidence, and the decisive question (accuracy and tokens of GraphQL versus discrete REST tools) lacks an independent public measurement.

## Limitations

- Reddit (r/graphql, r/webdev, r/ExperiencedDevs, r/programming) is not accessible to the search tool; X, Bluesky, podcasts and GitHub Discussions were not obtained. The sample bias toward HN and blogs is high.
- Could not be read: DZone "graphql-ai-agents" and the ITNext comparison article (both HTTP 403); the GraphQLConf 2026 PDF "GraphQL Meets LLMs" (binary content without text); the CEUR-WS paper presentation.
- The HN thread on advanced tool use was read up to character 100,000 of 144,718; the last 44,718 showed no GraphQL mentions on retry, but an automatic summary may have omitted comments. The fetch tool's summaries come from a small model; long quotes should be verified at the source.
- HN dates inferred from "N months ago". The dates of two DEV entries do not include the year.
- Pan's article is partly behind a paywall.
- The Stack Overflow 2025 survey showed no GraphQL in the retrieved portion; there is no adoption data.
- Only one case (yureki) reports real figures for agent plus GraphQL; it is self-reported and unverified.
- The search for independent comparisons (arXiv, benchmarks) found none comparing GraphQL and REST for agents; the figures from MindStudio and other aggregators could not be verified and are not used.

## References

```bibtex
@misc{prior2026graphqlrest,
  title = {GraphQL versus REST in an API framework when AI agents write almost all the code},
  year = {2026},
  note = {Internal report of the modular\_api repository, docs/research/2026-11-graphql-vs-rest-with-ai-agents.md. Accessed: 2026-11-28},
  url = {docs/research/2026-11-graphql-vs-rest-with-ai-agents.md}
}

@misc{hn2025claudetools,
  title = {Claude Advanced Tool Use (Hacker News thread)},
  year = {2025},
  note = {673 points, 266 comments. Accessed: 2026-11-28},
  url = {https://news.ycombinator.com/item?id=46038047}
}

@misc{hn2026mcprest,
  title = {MCP is basically just: 1. a REST-like API 2. with a spec (Hacker News thread)},
  year = {2026},
  note = {Accessed: 2026-11-28},
  url = {https://news.ycombinator.com/item?id=49179100}
}

@misc{hn2025mcpcomplex,
  title = {Hacker News thread on MCP complexity (comments by mbroecheler and \_pdp\_)},
  year = {2025},
  note = {Accessed: 2026-11-28},
  url = {https://news.ycombinator.com/item?id=43487950}
}

@misc{hn2025texttographql,
  title = {Text-to-GraphQL MCP Server (Hacker News thread)},
  year = {2025},
  note = {Accessed: 2026-11-28},
  url = {https://hn.nuxt.dev/item/44310559}
}

@misc{hn2026skills,
  title = {Show HN: Teaching AI agents to write better GraphQL},
  year = {2026},
  note = {Accessed: 2026-11-28},
  url = {https://news.ycombinator.com/item?id=46885859}
}

@misc{hn2026microservices,
  title = {Does coding with LLMs mean more microservices? (Hacker News thread)},
  year = {2026},
  note = {Accessed: 2026-11-28},
  url = {https://news.ycombinator.com/item?id=47656335}
}

@misc{schmidt2026comeback,
  author = {Schmidt, Stephan},
  title = {Will AI Agents Bring GraphQL Back? GraphQL vs REST for AI},
  year = {2026},
  note = {Accessed: 2026-11-28},
  url = {https://www.amazingcto.com/graphql-comeback-because-of-ai/}
}

@misc{pan2026client,
  author = {Pan, Tian},
  title = {GraphQL Finally Found Its Client, and It Isn't Human},
  year = {2026},
  note = {Accessed: 2026-11-28},
  url = {https://tianpan.co/blog/2026/07/02/graphql-finally-found-its-client}
}

@misc{edwin2026travel,
  author = {Edwin, Maslin},
  title = {GraphQL vs REST for Travel APIs: Our Decision},
  year = {2026},
  note = {Accessed: 2026-11-28},
  url = {https://nowah.xyz/blog/graphql-vs-rest-travel-apis-decision}
}

@misc{yureki2025migration,
  author = {yureki\_lab},
  title = {How I Migrated 40 REST Endpoints to GraphQL With Claude Code in 12 Days},
  year = {2025},
  note = {DEV Community. Year not shown on page. Accessed: 2026-11-28},
  url = {https://dev.to/yureki_lab/how-i-migrated-40-rest-endpoints-to-graphql-with-claude-code-in-12-days-5b8i}
}

@misc{james2025broke,
  author = {James, Andrew},
  title = {I Replaced My REST API with GraphQL: Here's What Broke},
  year = {2025},
  note = {DEV Community. Year not shown on page. Accessed: 2026-11-28},
  url = {https://dev.to/andrewjames/i-replaced-my-rest-api-with-graphql-heres-what-broke-4n38}
}

@misc{mihokoto2026jsonrpc,
  author = {CallmeMiho},
  title = {Stop Building REST APIs for AI Agents (Use JSON-RPC)},
  year = {2026},
  note = {DEV Community. Accessed: 2026-11-28},
  url = {https://dev.to/mihokoto/stop-building-rest-apis-for-ai-agents-use-json-rpc-hce}
}

@misc{cloudflare2025codemode,
  author = {Varda, Kenton and Pai, Sunil},
  title = {Code Mode: the better way to use MCP},
  year = {2025},
  note = {Cloudflare blog, vendor. Accessed: 2026-11-28},
  url = {https://blog.cloudflare.com/code-mode/}
}

@misc{anthropic2025codeexec,
  author = {Jones, Adam and Kelly, Conor},
  title = {Code execution with MCP},
  year = {2025},
  note = {Anthropic Engineering. Accessed: 2026-11-28},
  url = {https://www.anthropic.com/engineering/code-execution-with-mcp}
}

@misc{thoughtworks2025radar,
  title = {GraphQL as data access pattern for LLMs},
  year = {2025},
  note = {Thoughtworks Technology Radar, ring Assess. Accessed: 2026-11-28},
  url = {https://www.thoughtworks.com/radar/techniques/graphql-as-data-access-pattern-for-llms}
}

@misc{graphqlwg2026nov,
  author = {Qu, Kewei},
  title = {GraphQL AI Working Group Recap: November 2025},
  year = {2026},
  note = {graphql.org. Accessed: 2026-11-28},
  url = {https://graphql.org/blog/2026-01-20-recap-nov-2025-ai-wg/}
}

@misc{grafbase2025context,
  author = {Rabier, Benjamin},
  title = {Solving context explosion in GraphQL MCP servers},
  year = {2025},
  note = {Grafbase blog, vendor, date not shown. Accessed: 2026-11-28},
  url = {https://grafbase.com/blog/managing-mcp-context-graphql}
}

@misc{arize2025text,
  author = {Abercrombie, Anthony and Moehlenbrock, Lucas and Gilhuly, John},
  title = {Text-to-GraphQL MCP Server},
  year = {2025},
  note = {Arize AI blog, vendor. Accessed: 2026-11-28},
  url = {https://arize.com/blog/text-to-graphql-mcp-server/}
}

@misc{encore2026typesafe,
  author = {Cernja, Ivan},
  title = {Type-safe APIs for AI agents},
  year = {2026},
  note = {Encore blog, vendor. Accessed: 2026-11-28},
  url = {https://encore.dev/articles/type-safe-apis-ai-agents}
}

@misc{so2025survey,
  title = {Stack Overflow Developer Survey 2025: Technology},
  year = {2025},
  note = {Accessed: 2026-11-28},
  url = {https://survey.stackoverflow.co/2025/technology/}
}
```
