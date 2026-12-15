// Shared by the isolated VM and the local browser probe. Only synthetic
// transcripts and page-local callbacks are available, no plugin is loaded.
(function(root) {
  root.mountTestTavern = function({config={},items=[],call,post,popup,libs={},model='gpt-4o'}={}) {
    const calls=[],posts=[],bus=new Map(),notifications=[];
    const events={
      on(type,handler){if(!bus.has(type))bus.set(type,new Set());bus.get(type).add(handler);},
      once(type,handler){const listener=(...args)=>{this.off(type,listener);return handler(...args);};this.on(type,listener);},
      off(type,handler){bus.get(type)?.delete(handler);},
      async emit(type,...args){for(const fn of bus.get(type) || [])await fn(...args);}
    };
    const parent={
      name1:'Player',name2:'Anne',extensionSettings:{},eventSource:events,
      event_types:{CHAT_COMPLETION_SETTINGS_READY:'ready',TOOL_CALLS_PERFORMED:'tools',TOOL_CALLS_RENDERED:'rendered'},
      chat:[{name:'Player',mes:'first',is_user:true,turn_id:'a',sequence:1},
        {name:'Anne',mes:'second',is_user:false,turn_id:'a',sequence:1,extra:{speaker:1}}],
      saveSettingsDebounced(){},saveSettings(){}
    };
    const vars={chat:{},global:{}};
    root.__stOpenAIModule={oai_settings:{stream_openai:true,chat_completion_source:'openai',openai_model:model,openai_max_context:8192,
      prompts:[{identifier:'example',content:'local'}]}};
    root.__stScriptModule={};
    root.__stEventSource=events;
    root.SillyTavern={libs,getContext:()=>parent};
    root.TavernHelper={
      getLoadedPresetName:()=>'Rain',
      getVariables:scope=>({...vars[scope?.type || scope || 'chat']}),
      replaceVariables(value,scope){vars[scope?.type || scope || 'chat']={...value};return value;},
      generateQuietPrompt(){throw Error('No model');},
      setChatMessages(){throw Error('No native edits');},
      callGenericPopup:popup || (async()=>{throw Error('No native popup');})
    };
    root.toastr=Object.fromEntries(['success','warning','info','error'].map(type=>[type,(...args)=>notifications.push([type,...args])]));
    const catalog={
      cast:[{name:'Anne',avatar:'one.png',speaker:true}],card:{name:'Anne'},
      cardSharing:{avatar:'one.png',fingerprint:'synthetic',fields:{},writable:['test'],revisions:{}},
      presetRegexOwner:'approved',
      presetRegexes:[{scope:'preset',script_name:'word',find_regex:'/second/g',replace_string:'replacement',
        stages:['display'],placement:[2],enabled:true}]
    };
    const runtime=root.__yjInstall({session:'synthetic',preset:'approved',catalog,automatic:false,...config},[],items,
      message=>{posts.push(message);return post?.(message);},async message=>{
        calls.push(message);
        if(!call)throw Error('Unexpected native request '+message.type);
        return await call(message);
      });
    return {runtime,calls,posts,bus,events,parent,notifications,context:root.SillyTavern.getContext()};
  };
})(window);
